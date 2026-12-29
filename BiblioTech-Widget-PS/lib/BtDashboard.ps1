# ============================================================================
#  Tableau de bord (analyse d'activité) : fenêtre WebView2 (profil partagé = session
#  SSO) qui charge une URL Confluence légère puis y INJECTE une page de graphiques :
#  les appels REST partent donc de l'origine Confluence (same-origin + cookie), comme
#  la recherche. Graphiques en SVG intégré (aucune bibliothèque externe).
#    - commentaires / réponses par jour, comparaison avec la période précédente ;
#    - commentaires sans réponse + délai de première réponse ;
#    - jours × heures d'activité ;
#    - activité éditoriale (fiches créées / mises à jour), nouvelles consignes ;
#    - fiches à revoir (> 12 mois sans mise à jour), répartition par rubrique ;
#    - consignes phares (consultations Confluence Analytics si l'API répond, sinon
#      repli), « J'aime » ; pages les plus commentées, contributeurs.
#  Les essais d'API incertains sont journalisés en [DASH] (calibrage terrain).
#  Export Excel (COM) avec graphiques natifs et liens.
# ============================================================================

$script:BtDashXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        Title="Biblio-Tech · Tableau de bord" Width="1240" Height="860" MinWidth="760" MinHeight="520"
        WindowStartupLocation="CenterScreen" Background="{DynamicResource BtPanel}">
  <Grid x:Name="Host" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"/>
</Window>
'@

$script:BtDashJs = @'
(function(P){
  if (window.__btDash) return 'déjà chargé';
  window.__btDash = true;
  var base = P.base, SPACE = P.space ? ' AND space = "' + P.space + '"' : '';
  function log(m){ try { window.chrome.webview.postMessage(String(m)); } catch(e){} }
  function txt(v){ return (v===null||v===undefined) ? '' : String(v); }
  function esc(s){ return txt(s).replace(/[&<>"]/g, function(c){ return {'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]; }); }
  function ymd(d){ return d.getFullYear() + '-' + ('0'+(d.getMonth()+1)).slice(-2) + '-' + ('0'+d.getDate()).slice(-2); }
  function fr(s){ return s ? s.slice(8,10) + '/' + s.slice(5,7) + '/' + s.slice(0,4) : ''; }
  function addDays(d, n){ var x = new Date(d.getTime()); x.setDate(x.getDate()+n); return x; }
  function D(s){ return new Date(s + 'T00:00:00'); }
  function get(u){
    return fetch(base + u, {credentials:'same-origin', headers:{'Accept':'application/json'}}).then(function(r){
      if (r.status === 401) throw new Error('session expirée (401)');
      if (!r.ok) throw new Error('HTTP ' + r.status);
      if (txt(r.headers.get('content-type')).indexOf('json') < 0) throw new Error('réponse non JSON');
      return r.json();
    });
  }
  // Tous les résultats d'une requête CQL (contenu), jusqu'à max.
  function searchAll(cql, expand, max, onProgress){
    var all = [];
    function page(start){
      return get('/rest/api/content/search?cql=' + encodeURIComponent(cql) + '&start=' + start + '&limit=50' + (expand ? '&expand=' + encodeURIComponent(expand) : ''))
        .then(function(j){
          var res = j.results || []; all = all.concat(res);
          if (onProgress) onProgress(all.length, j.totalSize);
          if (res.length && j._links && j._links.next && all.length < max) return page(start + res.length);
          return all;
        });
    }
    return page(0);
  }
  // Nombre de résultats (sans les charger).
  function count(cql){
    return get('/rest/api/search?cql=' + encodeURIComponent(cql) + '&limit=1')
      .then(function(j){ return (typeof j.totalSize === 'number') ? j.totalSize : null; }, function(){ return null; });
  }

  // ---------- périmètre suivi ----------
  // TOUT le tableau de bord est limité aux fiches rattachées aux pages P.scope (section TAM de
  // l'accueil + pôles ajoutés) : ces pages et toutes leurs descendantes. Périmètre illisible =
  // message, jamais tout le site ; partie introuvable (P.miss) = signalée, jamais ignorée en silence.
  var SCOPE = '', roots = {}, miss = [], scopeP = null;
  function resolveLink(l){
    // Pôle connu par son seul titre (absent des rubriques lues sur l'accueil) : recherché sous l'accueil.
    if (l.find) {
      if (!/^\d+$/.test(txt(P.homeId))) return Promise.resolve(null);
      return get('/rest/api/content/search?limit=1&cql=' + encodeURIComponent('type = page AND ancestor = ' + P.homeId + ' AND title = "' + txt(l.t).replace(/["\\]/g, '') + '"'))
        .then(function(j){ var c = (j.results || [])[0]; return c ? { id: txt(c.id), t: txt(l.t) } : null; }, function(){ return null; });
    }
    if (/^\d+$/.test(txt(l.id))) return Promise.resolve({ id: txt(l.id), t: txt(l.t) });
    // Lien court : /display/ESPACE[/Titre] ou /spaces/ESPACE[/overview].
    var path = ''; try { path = new URL(l.u, base + '/').pathname; } catch(e){}
    function dec(s){ try { return decodeURIComponent(txt(s).replace(/\+/g, ' ')); } catch(e){ return ''; } }
    var m = path.match(/\/display\/([^\/~][^\/]*)(?:\/([^\/]+))?\/?$/) || path.match(/\/spaces\/([^\/~][^\/]*)(?:\/overview)?\/?$/);
    var none = function(){ return null; };
    if (!m) return Promise.resolve(null);
    if (m[2]) return get('/rest/api/content?type=page&limit=1&spaceKey=' + encodeURIComponent(dec(m[1])) + '&title=' + encodeURIComponent(dec(m[2])))
      .then(function(j){ var c = (j.results || [])[0]; return c ? { id: txt(c.id), t: txt(l.t) } : null; }, none);
    return get('/rest/api/space/' + encodeURIComponent(dec(m[1])) + '?expand=homepage')
      .then(function(j){ return j.homepage ? { id: txt(j.homepage.id), t: txt(l.t) } : null; }, none);
  }
  function scope(){
    if (!scopeP) scopeP = Promise.all((P.scope || []).map(resolveLink)).then(function(r){
      var lost = 0;
      miss = (P.miss || []).map(txt);
      r.forEach(function(x, i){
        if (!x || !/^\d+$/.test(x.id)) { if (P.scope[i].find) miss.push(txt(P.scope[i].t)); else lost++; return; }
        if (x.id !== txt(P.homeId) && !roots[x.id]) roots[x.id] = x.t;      // l'accueil couvrirait tout le site
      });
      var ids = Object.keys(roots);
      log('[DASH] périmètre : ' + ids.length + ' page(s) de départ' + (lost ? ', ' + lost + ' lien(s) non résolu(s)' : '') + (miss.length ? ' ; NON TROUVÉ : ' + miss.join(' | ') : ''));
      if (!ids.length) { scopeP = null; $('scope').textContent = 'Périmètre introuvable : aucun chiffre affiché.'; throw new Error('périmètre introuvable sur la page d\'accueil (' + miss.join(', ') + ').'); }
      if (miss.length) scopeP = null;                                       // « Actualiser » réessaie
      SCOPE = ' AND (id in (' + ids.join(',') + ') OR ancestor in (' + ids.join(',') + '))';
      $('scope').textContent = 'Périmètre : ' + scopeNames().join(' · ');
    });
    return scopeP;
  }
  // Pages de départ affichées à l'écran et dans les exports ; ce qui manque y figure aussi.
  function scopeNames(){
    return Object.keys(roots).map(function(i){ return roots[i] || i; }).concat(miss.map(function(m){ return '⚠ non trouvé, donc non compté : ' + m; }));
  }
  // Rubrique d'une fiche : la page de départ dont elle dépend (la plus proche).
  function rubOf(c){
    if (roots[txt(c.id)] !== undefined) return roots[txt(c.id)] || txt(c.title);
    var a = (c.ancestors || []).filter(function(x){ return roots[txt(x.id)] !== undefined; }).pop();
    return a ? (roots[txt(a.id)] || txt(a.title)) : '';
  }
  // Commentaires des seules fiches du périmètre. Le champ CQL « ancestor » n'est garanti que pour
  // les PAGES : on demande donc lesquelles des fiches commentées en font partie, puis on filtre.
  function inScope(comments, meta){
    var ids = {}; comments.forEach(function(c){ var i = txt(c.container && c.container.id); if (/^\d+$/.test(i) && !meta[i]) ids[i] = 1; });
    var l = Object.keys(ids), p = Promise.resolve();
    for (var i = 0; i < l.length; i += 40) (function(ch){
      p = p.then(function(){ return searchAll('type = page AND id in (' + ch.join(',') + ')' + SCOPE, 'ancestors,version,history', 60); })
           .then(function(res){ res.forEach(function(c){ meta[txt(c.id)] = { rub: rubOf(c), lu: txt(c.version && c.version.when), own: [userId(c.history && c.history.createdBy), userId(c.version && c.version.by)].filter(Boolean) }; }); });
    })(l.slice(i, i + 40));
    return p.then(function(){ return comments.filter(function(c){ return !!meta[txt(c.container && c.container.id)]; }); });
  }

  // ---------- offreurs et référents techniques ----------
  // Ce sont eux qui répondent : leur commentaire n'est pas une question, et il traite celles posées
  // AVANT lui sur la même fiche. Reconnus par leurs groupes Confluence (nom contenant un mot de
  // P.experts), ou comme auteur / dernier rédacteur de la fiche commentée. Rien n'est stocké.
  var XP = {}, xpAsked = {}, xpGroups = {}, xpKo = '';
  function userId(u){ return u ? txt(u.userKey || u.username || u.displayName) : ''; }
  function plain(s){ s = txt(s); try { s = s.normalize('NFD').replace(/[\u0300-\u036f]/g, ''); } catch(e){} return s.toLowerCase(); }
  function findExperts(comments, alive){
    var words = (P.experts || []).map(plain).filter(Boolean), todo = [], seen = {}, i = 0, ok = 0, bad = 0;
    comments.forEach(function(c){
      var u = (c.history || {}).createdBy, id = userId(u);
      if (id && (u.userKey || u.username) && !seen[id] && !xpAsked[id]) { seen[id] = 1; todo.push({ id: id, q: u.userKey ? 'key=' + encodeURIComponent(u.userKey) : 'username=' + encodeURIComponent(u.username), n: txt(u.displayName || u.username) }); }
    });
    if (!words.length) return Promise.resolve();
    todo = todo.slice(0, 500); xpKo = '';
    function one(){
      if (i >= todo.length || !alive() || (bad >= 5 && !ok)) return Promise.resolve();      // API fermée : on n'insiste pas
      var x = todo[i++];
      return get('/rest/api/user/memberof?limit=200&' + x.q).then(function(j){
        ok++; xpAsked[x.id] = 1;
        (j.results || []).forEach(function(g){
          var name = txt(g.name), pn = plain(name); if (!name) return;
          (xpGroups[name] = xpGroups[name] || {})[x.id] = 1;
          if (!XP[x.id] && words.some(function(w){ return pn.indexOf(w) >= 0; })) XP[x.id] = { n: x.n, g: name };
        });
      }, function(e){ bad++; xpKo = e.message; }).then(one);
    }
    return Promise.all([one(), one(), one()]).then(function(){
      if (ok) xpKo = '';
      // Journal : noms de GROUPES partagés par 2 commentateurs au moins (calibrage), jamais de personne.
      var rep = {}; comments.forEach(function(c){ if ((c.ancestors || []).some(function(a){ return a.type === 'comment'; })) rep[userId((c.history || {}).createdBy)] = 1; });
      var used = {}; Object.keys(XP).forEach(function(k){ used[XP[k].g] = 1; });
      log('[DASH] offreurs / référents : ' + Object.keys(XP).length + ' reconnu(s) sur ' + Object.keys(xpAsked).length + ' commentateur(s) vérifié(s)' + (bad ? ', ' + bad + ' échec(s) (' + xpKo + ')' : '') + ' ; groupe(s) : ' + (Object.keys(used).join(', ') || 'aucun'));
      if (todo.length && ok) log('[DASH] groupes des commentateurs (répondants / membres) : ' + Object.keys(xpGroups).map(function(g){ var m = Object.keys(xpGroups[g]); return { g: g, n: m.length, r: m.filter(function(k){ return rep[k]; }).length }; })
        .filter(function(x){ return x.n > 1; }).sort(function(a, b){ return b.r - a.r || a.n - b.n; }).slice(0, 15).map(function(x){ return x.g + ' (' + x.r + '/' + x.n + ')'; }).join(', '));
    });
  }
  // L'auteur de ce commentaire est-il un offreur / référent pour cette fiche ?
  function isExpert(c, meta){
    var id = userId((c.history || {}).createdBy), m = meta[txt(c.container && c.container.id)];
    return !!id && (!!XP[id] || !!(m && m.own.indexOf(id) >= 0));
  }

  document.title = 'Biblio-Tech · Tableau de bord TAM';
  // Palettes sombre / claire (reprises par l'export « page HTML », où le thème peut être forcé).
  var VD = '--bg:#0F172A;--card:#111C33;--line:#22314F;--txt:#E2E8F0;--mut:#94A3B8;--acc:#0088CE;--acc2:#F59E0B;--ok:#22C55E;--ko:#EF4444;--hdr:#0B1220;--btn:#16223D;--row:#1A2742;--tag:#3B2A0B;color-scheme:dark';
  var VL = '--bg:#F4F6FA;--card:#FFFFFF;--line:#D5DCE7;--txt:#1E293B;--mut:#5B6B82;--acc2:#B45309;--ok:#15803D;--ko:#DC2626;--hdr:#FFFFFF;--btn:#EEF2F7;--row:#E6EBF2;--tag:#FDF0D9;color-scheme:light';
  var CSS = `
    *{box-sizing:border-box} body{margin:0;background:var(--bg);color:var(--txt);font:13px "Segoe UI",sans-serif}
    header{position:sticky;top:0;z-index:2;background:var(--hdr);border-bottom:2px solid var(--acc);padding:12px 22px;display:flex;gap:12px;align-items:center;flex-wrap:wrap}
    h1{font-size:17px;margin:0 14px 0 0;font-weight:600} label{color:var(--mut)}
    input[type=date]{background:var(--bg);color:var(--txt);border:1px solid var(--line);border-radius:6px;padding:5px 8px}
    button{background:var(--btn);color:var(--txt);border:1px solid var(--line);border-radius:14px;padding:5px 12px;cursor:pointer}
    button:hover{border-color:var(--acc)} button.pri{background:var(--acc);border-color:var(--acc);color:#fff}
    #st{color:var(--mut);margin-left:auto}
    main{padding:16px 22px;display:grid;gap:14px}
    .kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(165px,1fr));gap:12px}
    .kpi{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:12px 14px}
    .kpi b{display:block;font-size:24px;font-weight:600;margin-top:4px} .kpi span{color:var(--mut)} .kpi small{display:block;margin-top:2px;color:var(--mut)}
    .up{color:var(--ok)!important} .down{color:var(--ko)!important} .warn b{color:var(--acc2)}
    .card{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:14px 16px;min-width:0}
    .card h2{font-size:14px;margin:0 0 10px;font-weight:600} p.note{color:var(--mut);margin:4px 0 10px}
    .two{display:grid;grid-template-columns:1fr 1fr;gap:14px}
    .row{display:grid;grid-template-columns:minmax(0,1fr) 130px 46px;gap:10px;align-items:center;padding:4px 0}
    a{color:var(--txt);text-decoration:none} a:hover{color:var(--acc)}
    .row a,.row span.k{white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
    .bar{height:8px;border-radius:4px;background:var(--acc)} .num{text-align:right;color:var(--mut)}
    table{width:100%;border-collapse:collapse} th{color:var(--mut);font-weight:400;text-align:left;padding:4px 6px;border-bottom:1px solid var(--line)}
    td{padding:5px 6px;border-bottom:1px solid var(--row);max-width:420px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
    .tag{display:inline-block;padding:0 6px;border-radius:8px;font-size:11px;background:var(--tag);color:var(--acc2)}
    .leg{display:flex;gap:16px;color:var(--mut);margin-bottom:6px;flex-wrap:wrap} .leg i{display:inline-block;width:10px;height:10px;border-radius:2px;margin-right:6px;vertical-align:-1px}
    svg text{fill:var(--mut);font-size:11px}
    .scroll{max-height:330px;overflow:auto}
    .prog{margin:4px 0 10px} .prog progress{appearance:none;display:block;width:100%;height:8px;margin-top:6px;border-radius:4px;overflow:hidden}
    .prog ::-webkit-progress-bar{background:var(--line)} .prog ::-webkit-progress-value{background:var(--acc)}
    .prog :indeterminate{background:linear-gradient(90deg,var(--line) 25%,var(--acc) 50%,var(--line) 75%) 0 0/200% 100%;animation:prog 1.4s linear infinite} .prog :indeterminate::-webkit-progress-bar{background:none}
    @keyframes prog{from{background-position:200% 0}}
    @media (max-width:950px){.two{grid-template-columns:1fr}}
  `;
  document.head.innerHTML = '<meta charset="utf-8"><title>Biblio-Tech · Tableau de bord TAM</title><style>:root{' + VD + '} @media (prefers-color-scheme: light){:root{' + VL + '}}' + CSS + '</style>';
  document.body.innerHTML = `
    <header><h1>📊 Tableau de bord Biblio-Tech · TAM</h1>
      <label>Du <input type="date" id="from"></label><label>au <input type="date" id="to"></label>
      <button data-d="1">Aujourd'hui</button><button data-d="7">7 j</button><button data-d="30">30 j</button><button data-d="90">90 j</button>
      <button class="pri" id="go">Actualiser</button><button id="xl" title="Classeur Excel avec graphiques et liens, enregistré dans Téléchargements">⬇ Exporter Excel</button><button id="ht" title="Page autonome à agencer (déplacer, retirer, ajouter des encarts), à présenter ou à reprendre dans PowerPoint / Power BI ; enregistrée dans Téléchargements">⬇ Exporter en page HTML</button><span id="st"></span></header>
    <main>
      <p class="note" id="scope" style="margin:0">Lecture du périmètre…</p>
      <div class="kpis" id="kpis"></div>
      <div class="card"><h2>Commentaires par jour</h2>
        <div class="leg"><span><i style="background:#0088CE"></i>Commentaires</span><span><i style="background:#F59E0B"></i>Réponses</span></div><div id="chart"></div></div>
      <div class="card"><h2>📝 Commentaires sans réponse <span class="note" id="unote"></span></h2><p class="note" id="xnote"></p><div class="scroll" id="unans"></div></div>
      <div class="two">
        <div class="card"><h2>⭐ Consignes phares — les plus consultées</h2><p class="note" id="vnote"></p><button class="pri noexp" id="vgo" hidden>Compter les vues de toutes les fiches</button><p class="prog noexp" id="vprog" hidden><span></span><progress aria-label="Avancement du comptage"></progress></p><div id="views"></div></div>
        <div class="card"><h2>💬 Pages les plus commentées</h2><div id="topc"></div></div>
      </div>
      <div class="card"><h2>👁️ Consultations par personne</h2><p class="note" id="pnote"></p><button class="pri noexp" id="pgo" hidden>Charger les consultations</button><p class="prog noexp" id="pprog" hidden><span></span><progress aria-label="Avancement du comptage"></progress></p><div class="scroll" id="people"></div></div>
      <div class="card"><h2>✍️ Activité éditoriale</h2>
        <div class="leg"><span><i style="background:#22C55E"></i>Fiches créées</span><span><i style="background:#0088CE"></i>Fiches mises à jour (dernière modification)</span></div><div id="edit"></div></div>
      <div class="two">
        <div class="card"><h2>🆕 Nouvelles consignes</h2><div class="scroll" id="newp"></div></div>
        <div class="card"><h2>⚠️ Fiches à revoir — actives mais non mises à jour depuis 12 mois</h2><p class="note" id="snote"></p><div class="scroll" id="stale"></div></div>
      </div>
      <div class="two">
        <div class="card"><h2>🗂️ Commentaires par rubrique</h2><div id="rub"></div></div>
        <div class="card"><h2>🕘 Jours et heures des commentaires</h2><div id="heat"></div></div>
      </div>
      <div class="two">
        <div class="card"><h2>❤️ Fiches les plus appréciées (J'aime)</h2><p class="note" id="lnote"></p><div id="likes"></div></div>
        <div class="card"><h2>👤 Contributeurs les plus actifs</h2><div id="topu"></div></div>
      </div>
    </main>`;

  var $ = function(id){ return document.getElementById(id); };
  var t0d = new Date(); $('from').value = ymd(addDays(t0d, -29)); $('to').value = ymd(t0d);
  Array.prototype.forEach.call(document.querySelectorAll('button[data-d]'), function(b){
    b.onclick = function(){ var n = +b.getAttribute('data-d'); var t = new Date(); $('to').value = ymd(t); $('from').value = ymd(addDays(t, -(n-1))); run(); };
  });
  $('go').onclick = function(){ run(); };
  var last = null;
  $('xl').onclick = function(){
    if (!last || !last.done) { $('st').textContent = 'Rien à exporter : attendez la fin du chargement.'; return; }
    $('st').textContent = 'Export Excel en cours…';
    log('EXPORT:' + JSON.stringify(last));
  };
  $('ht').onclick = function(){ exportHtml(); };
  // Liens des listes -> lecteur de l'appli (commentaire : la page défile jusqu'à lui) ;
  // Ctrl / Maj + clic -> navigateur. L'hôte revalide l'URL (Confluence seulement).
  document.addEventListener('click', function(e){
    var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
    if (!a || e.button !== 0) return;
    e.preventDefault();
    log('OPEN:' + JSON.stringify({ u: a.href, t: a.textContent || '', ext: !!(e.ctrlKey || e.shiftKey) }));
  });

  // ---------- rendus ----------
  function bars(list, max, link, suffix){
    if (!list || !list.length) return '<p class="note">Aucune donnée sur la période.</p>';
    return list.map(function(x){
      var w = Math.max(3, Math.round(100 * x.n / (max || 1)));
      var name = link && x.url ? '<a href="' + esc(x.url) + '" target="_blank" title="' + esc(x.k) + '">' + esc(x.k) + '</a>' : '<span class="k" title="' + esc(x.k) + '">' + esc(x.k) + '</span>';
      return '<div class="row">' + name + (suffix ? suffix(x) : '') + '<div><div class="bar" style="width:' + w + '%"></div></div><div class="num">' + x.n + '</div></div>';
    }).join('');
  }
  function topOf(map, n){ return Object.keys(map).map(function(k){ return map[k]; }).sort(function(a,b){ return b.n - a.n; }).slice(0, n); }
  function niceTop(max){
    var raw = Math.max(1, max) / 4, mag = Math.pow(10, Math.floor(Math.log10(raw)));
    var unit = [1, 2, 2.5, 5, 10].map(function(m){ return m * mag; }).filter(function(u){ return u >= raw && u >= 1 && (u % 1 === 0); })[0] || Math.ceil(raw);
    return unit * 4;
  }
  // Barres par jour : series = [{key, color}] ; stacked = empilées sinon côte à côte.
  function dayChart(days, series, stacked){
    var W = 1150, H = 230, L = 34, B = 26, T = 10, n = days.length;
    var max = Math.max.apply(null, days.map(function(d){ return stacked ? series.reduce(function(s, x){ return s + d[x.key]; }, 0) : Math.max.apply(null, series.map(function(x){ return d[x.key]; })); }));
    var top = niceTop(max), bw = (W - L - 6) / n, s = '<svg viewBox="0 0 ' + W + ' ' + H + '" width="100%" preserveAspectRatio="none" style="height:' + H + 'px">';
    for (var g = 0; g <= 4; g++) { var v = Math.round(top * g / 4), y = H - B - (H - B - T) * g / 4;
      s += '<line x1="' + L + '" x2="' + W + '" y1="' + y + '" y2="' + y + '" style="stroke:var(--line)"/><text x="' + (L-6) + '" y="' + (y+4) + '" text-anchor="end">' + v + '</text>'; }
    var every = Math.max(1, Math.ceil(n / 15));
    days.forEach(function(d, i){
      var x = L + 3 + i * bw, w = Math.max(1, bw - 2), acc = 0;
      var tip = '<title>' + d.label + ' : ' + series.map(function(z){ return d[z.key] + ' ' + z.name; }).join(', ') + '</title>';
      s += '<g>' + tip;
      series.forEach(function(z, k){
        var h = (H - B - T) * d[z.key] / top;
        if (stacked) { s += '<rect x="' + x + '" y="' + (H - B - acc - h) + '" width="' + w + '" height="' + h + '" fill="' + z.color + '" rx="2"/>'; acc += h; }
        else { var sw = w / series.length; s += '<rect x="' + (x + k * sw) + '" y="' + (H - B - h) + '" width="' + Math.max(1, sw - 1) + '" height="' + h + '" fill="' + z.color + '" rx="2"/>'; }
      });
      s += '<rect x="' + x + '" y="' + T + '" width="' + w + '" height="' + (H - B - T) + '" fill="transparent"/></g>';
      if (i % every === 0) s += '<text x="' + (x + w/2) + '" y="' + (H - 8) + '" text-anchor="middle">' + d.label.slice(0,5) + '</text>';
    });
    return s + '</svg>';
  }
  var PAL = ['#0088CE','#F59E0B','#22C55E','#A855F7','#EF4444','#14B8A6','#EAB308','#64748B'];
  function donut(list){
    if (!list.length) return '<p class="note">Aucune donnée.</p>';
    var tot = list.reduce(function(s, x){ return s + x.n; }, 0), a0 = -Math.PI / 2, cx = 110, cy = 110, R = 95, r = 58;
    var s = '<div style="display:flex;gap:18px;align-items:center;flex-wrap:wrap"><svg width="220" height="220" viewBox="0 0 220 220">';
    list.forEach(function(x, i){
      var a1 = a0 + 2 * Math.PI * x.n / tot, big = (a1 - a0) > Math.PI ? 1 : 0, c = PAL[i % PAL.length];
      if (list.length === 1) { s += '<circle cx="110" cy="110" r="76" fill="none" stroke="' + c + '" stroke-width="37"/>'; }
      else s += '<path d="M' + (cx + R*Math.cos(a0)) + ' ' + (cy + R*Math.sin(a0)) + ' A' + R + ' ' + R + ' 0 ' + big + ' 1 ' + (cx + R*Math.cos(a1)) + ' ' + (cy + R*Math.sin(a1))
        + ' L' + (cx + r*Math.cos(a1)) + ' ' + (cy + r*Math.sin(a1)) + ' A' + r + ' ' + r + ' 0 ' + big + ' 0 ' + (cx + r*Math.cos(a0)) + ' ' + (cy + r*Math.sin(a0)) + ' Z" fill="' + c + '"><title>' + esc(x.k) + ' : ' + x.n + '</title></path>';
      a0 = a1;
    });
    s += '<text x="110" y="106" text-anchor="middle" style="font-size:22px;fill:var(--txt)">' + tot + '</text><text x="110" y="126" text-anchor="middle">commentaires</text></svg><div>';
    list.forEach(function(x, i){ s += '<div style="padding:2px 0"><i style="display:inline-block;width:10px;height:10px;border-radius:2px;margin-right:6px;background:' + PAL[i % PAL.length] + '"></i>' + esc(x.k) + ' <span class="num">' + x.n + ' (' + Math.round(100 * x.n / tot) + ' %)</span></div>'; });
    return s + '</div></div>';
  }
  var DOW = ['Lun','Mar','Mer','Jeu','Ven','Sam','Dim'];
  function heatmap(h){
    var max = 1; h.forEach(function(r){ r.forEach(function(v){ if (v > max) max = v; }); });
    var cw = 22, ch = 22, L = 36, T = 18, s = '<svg viewBox="0 0 ' + (L + 24 * cw) + ' ' + (T + 7 * ch) + '" width="100%">';
    for (var hh = 0; hh < 24; hh += 2) s += '<text x="' + (L + hh * cw + cw/2) + '" y="12" text-anchor="middle">' + hh + 'h</text>';
    h.forEach(function(r, d){
      s += '<text x="' + (L - 6) + '" y="' + (T + d * ch + 15) + '" text-anchor="end">' + DOW[d] + '</text>';
      r.forEach(function(v, hh){
        var o = v ? 0.15 + 0.85 * v / max : 0.04;
        s += '<rect x="' + (L + hh * cw + 1) + '" y="' + (T + d * ch + 1) + '" width="' + (cw - 2) + '" height="' + (ch - 2) + '" rx="3" fill="#0088CE" fill-opacity="' + o.toFixed(2) + '"><title>' + DOW[d] + ' ' + hh + 'h : ' + v + ' commentaire(s)</title></rect>';
      });
    });
    return s + '</svg>';
  }
  function kpi(label, value, sub, cls){ return '<div class="kpi ' + (cls || '') + '"><span>' + label + '</span><b>' + value + '</b>' + (sub ? '<small>' + sub + '</small>' : '') + '</div>'; }
  function delta(cur, prev){
    if (prev === null || prev === undefined || cur === null) return '';
    if (!prev) return cur ? '<span class="up">nouveau vs période préc.</span>' : '';
    var p = Math.round(100 * (cur - prev) / prev);
    return '<span class="' + (p >= 0 ? 'up' : 'down') + '">' + (p >= 0 ? '+' : '') + p + ' %</span> vs période préc. (' + prev + ')';
  }
  function hours(x){ if (x === null || x === undefined) return '–'; return x < 48 ? Math.round(x) + ' h' : Math.round(x / 24 * 10) / 10 + ' j'; }

  function renderKpis(S){
    var k = S.k, h = '';
    h += kpi('Commentaires postés', k.comments, delta(k.comments, k.prevComments));
    h += kpi('dont réponses', k.replies, k.comments ? Math.round(100 * k.replies / k.comments) + ' % des commentaires' : '');
    h += kpi('Sans réponse', k.unanswered === null ? '…' : k.unanswered, k.questions ? 'sur ' + k.questions + ' question(s) de la période' : '', k.unanswered ? 'warn' : '');
    h += kpi('Délai médian 1re réponse', hours(k.medianH), k.avgH !== null && k.avgH !== undefined ? 'moyenne ' + hours(k.avgH) : '');
    h += kpi('Répondu en moins de 48 h', k.pct48 === null || k.pct48 === undefined ? '–' : k.pct48 + ' %', '');
    h += kpi('Pages commentées', k.pagesCommented, '');
    h += kpi('Contributeurs', k.users, '');
    h += kpi('Nouvelles fiches', k.created === null ? '…' : k.created, delta(k.created, k.prevCreated));
    h += kpi('Fiches mises à jour', k.updated === null ? '…' : k.updated, delta(k.updated, k.prevUpdated));
    h += kpi('Fiches > 12 mois sans mise à jour', k.stale12 === null ? '…' : k.stale12, 'sur l\'ensemble du périmètre', k.stale12 ? 'warn' : '');
    $('kpis').innerHTML = h;
  }

  // ---------- chargement ----------
  var runId = 0, SPACE_P = '';
  function run(){
    var id = ++runId, from = $('from').value, to = $('to').value;
    if (!from || !to || from > to) { $('st').textContent = 'Plage de dates invalide.'; return; }
    var t0 = Date.now(), today = ymd(new Date());
    var toNext = ymd(addDays(D(to), 1)), nDays = Math.round((D(toNext) - D(from)) / 864e5);
    var pFrom = ymd(addDays(D(from), -nDays));            // période précédente de même durée
    var rng = function(f, t){ return ' >= "' + f + '" AND created < "' + t + '"'; };
    var S = { k: { comments: 0, replies: 0, questions: 0, unanswered: null, medianH: null, avgH: null, pct48: null, pagesCommented: 0, users: 0,
                   created: null, updated: null, stale12: null, prevComments: null, prevCreated: null, prevUpdated: null } };
    last = { done: false, from: from, to: to, base: base };
    var alive = function(){ return id === runId; };
    $('st').textContent = 'Chargement des commentaires…';
    var EXP = 'ancestors,container,history';
    var cqlC = 'type = comment AND created' + rng(from, toNext) + SPACE;

    $('people').innerHTML = ''; $('pgo').hidden = true; $('vgo').hidden = true; $('pnote').textContent = ''; progress(S);
    S.meta = {};
    var truncated = false;
    scope().then(function(){ return searchAll(cqlC, EXP, P.max, function(n, tot){ if (alive()) $('st').textContent = 'Chargement des commentaires… ' + n + (tot ? ' / ' + tot : ''); }); })
    .then(function(all){ truncated = all.length >= P.max; return inScope(all, S.meta); })
    .then(function(all){
      if (!alive()) return;
      // Réponses postées APRÈS la période (pour savoir si une question a eu une réponse).
      var later = (toNext <= today) ? searchAll('type = comment AND created >= "' + toNext + '"' + SPACE, EXP, P.max) : Promise.resolve([]);
      return later.catch(function(){ return []; }).then(function(after){
        after = after.filter(function(c){ return !!S.meta[txt(c.container && c.container.id)]; });
        if (alive()) $('st').textContent = 'Identification des offreurs et des référents techniques…';
        return findExperts(all.concat(after), alive).then(function(){ return { all: all, after: after }; });
      });
    })
    .then(function(R){
      if (!R || !alive()) return;
      var all = R.all, dayMap = {}, pages = {}, users = {}, heat = [], nReply = 0;
      for (var i = 0; i < 7; i++) { heat.push([]); for (var j = 0; j < 24; j++) heat[i].push(0); }
      for (var d = D(from); ymd(d) <= to; d = addDays(d, 1)) dayMap[ymd(d)] = { c:0, r:0, cr:0, up:0, label: fr(ymd(d)) };
      var cAnc = function(c){ return (c.ancestors || []).filter(function(a){ return a.type === 'comment'; }); };
      var qs = {};      // questions (commentaires de 1er niveau) de la période, hors offreurs et référents
      var xq = 0, xdates = {}, lastOf = {}, near = {};     // leurs commentaires et le dernier de chaque fiche
      all.concat(R.after).forEach(function(c){
        var pk = txt(c.container && c.container.id), d = new Date(txt((c.history || {}).createdDate)); if (isNaN(d)) return;
        var x = isExpert(c, S.meta);
        if (x) { (xdates[pk] = xdates[pk] || []).push(d); near[userId(c.history.createdBy)] = 1; }
        if (!lastOf[pk] || d >= lastOf[pk].d) lastOf[pk] = { d: d, x: x };
      });
      all.forEach(function(c){
        var h = c.history || {}, when = txt(h.createdDate), day = when.slice(0, 10), isReply = cAnc(c).length > 0;
        var by = txt(h.createdBy && (h.createdBy.displayName || h.createdBy.username));
        if (isReply) nReply++;
        if (dayMap[day]) { if (isReply) dayMap[day].r++; else dayMap[day].c++; }
        var dt = new Date(when); if (!isNaN(dt)) heat[(dt.getDay() + 6) % 7][dt.getHours()]++;
        var ct = c.container || {}, pk = txt(ct.id || ct.title), purl = ct._links && ct._links.webui ? base + ct._links.webui : '';
        if (pk) { pages[pk] = pages[pk] || { id: txt(ct.id), k: txt(ct.title), n:0, url: purl }; pages[pk].n++; }
        if (by) { users[by] = users[by] || { k: by, n:0 }; users[by].n++; }
        if (!isReply && isExpert(c, S.meta)) xq++;
        else if (!isReply) qs[c.id] = { pk: txt(ct.id), id: c.id, k: txt(ct.title), page: purl, url: purl ? purl + (purl.indexOf('?') < 0 ? '?' : '&') + 'focusedCommentId=' + c.id + '#comment-' + c.id : '', by: by, when: when, first: null };
      });
      // 1re réponse d'un AUTRE contributeur à chaque question.
      all.concat(R.after).forEach(function(c){
        var anc = cAnc(c); if (!anc.length) return;
        var q = qs[anc[0].id]; if (!q) return;
        var h = c.history || {}, by = txt(h.createdBy && (h.createdBy.displayName || h.createdBy.username));
        if (by && by === q.by) return;
        var t = new Date(txt(h.createdDate)); if (isNaN(t)) return;
        if (!q.first || t < q.first) q.first = t;
      });
      var ql = Object.keys(qs).map(function(k){ return qs[k]; }), delays = [], now = new Date(), un = [];
      // Commentaire ultérieur d'un offreur / référent sur la fiche, même hors du fil : question traitée.
      var xdone = 0;
      ql.forEach(function(q){
        var at = new Date(q.when), x = (xdates[q.pk] || []).filter(function(d){ return d > at; }).sort(function(a, b){ return a - b; })[0];
        if (!x) return;
        if (!q.first) xdone++;
        if (!q.first || x < q.first) q.first = x;
      });
      ql.forEach(function(q){
        if (q.first) delays.push((q.first - new Date(q.when)) / 36e5);
        else un.push({ k: q.k, url: q.url, by: q.by, date: q.when.slice(0, 10), age: Math.floor((now - new Date(q.when)) / 864e5) });
      });
      delays.sort(function(a, b){ return a - b; });
      un.sort(function(a, b){ return b.age - a.age; });
      var k = S.k;
      k.comments = all.length; k.replies = nReply; k.questions = ql.length; k.unanswered = un.length;
      var mid = Math.floor(delays.length / 2);
      k.medianH = !delays.length ? null : (delays.length % 2 ? delays[mid] : (delays[mid - 1] + delays[mid]) / 2);
      k.avgH = delays.length ? delays.reduce(function(s, x){ return s + x; }, 0) / delays.length : null;
      k.pct48 = ql.length ? Math.round(100 * delays.filter(function(x){ return x <= 48; }).length / ql.length) : null;
      k.pagesCommented = Object.keys(pages).length; k.users = Object.keys(users).length;
      S.days = Object.keys(dayMap).sort().map(function(x){ return dayMap[x]; });
      S.pages = pages; S.users = users; S.heat = heat; S.un = un; S.lastOf = lastOf;
      renderKpis(S);
      $('chart').innerHTML = dayChart(S.days, [{key:'c', name:'commentaire(s)', color:'#0088CE'}, {key:'r', name:'réponse(s)', color:'#F59E0B'}], true);
      $('unote').textContent = un.length ? '— ' + un.length + ' en attente (les plus anciennes en premier)' : '';
      var xg = Object.keys(XP).filter(function(i){ return near[i]; }), xo = Object.keys(near).length - xg.length;
      S.xnote = 'Offreurs et référents techniques écartés : ' + xq + ' de leurs commentaires non comptés comme questions, ' + xdone + ' question(s) considérée(s) comme traitée(s) car l\'un d\'eux a commenté ensuite.';
      $('xnote').textContent = S.xnote + ' Reconnus : ' + (xg.length ? xg.slice(0, 15).map(function(i){ return XP[i].n; }).join(', ') + (xg.length > 15 ? '… (' + xg.length + ')' : '') + ' (par leur groupe Confluence)' : 'aucun par groupe Confluence' + (xpKo ? ' (groupes non lisibles : ' + xpKo + ')' : ''))
        + (xo ? ' ; ' + xo + ' comme auteur(s) ou dernier(s) rédacteur(s) de la fiche' : '') + '.';
      $('unans').innerHTML = un.length ? '<table><tr><th>Fiche</th><th>Auteur</th><th>Posté le</th><th>En attente</th></tr>' + un.slice(0, 100).map(function(u){
          return '<tr><td><a href="' + esc(u.url) + '" target="_blank" title="' + esc(u.k) + '">' + esc(u.k) + '</a></td><td>' + esc(u.by) + '</td><td>' + fr(u.date) + '</td><td>' + (u.age >= 7 ? '<span class="tag">' + u.age + ' j</span>' : u.age + ' j') + '</td></tr>'; }).join('') + '</table>'
        : '<p class="note">Aucune question en attente sur la période. 👍</p>';
      var tp = topOf(pages, 12); S.tp = tp;
      $('topc').innerHTML = bars(tp, tp.length ? tp[0].n : 1, true);
      var tu = topOf(users, 12); $('topu').innerHTML = bars(tu, tu.length ? tu[0].n : 1, false);
      $('heat').innerHTML = heatmap(heat);
      $('st').textContent = all.length + ' commentaire(s) · chargement des indicateurs complémentaires…';
      log('[DASH] ' + from + '..' + to + ' : ' + all.length + ' commentaire(s), ' + nReply + ' réponse(s), ' + ql.length + ' question(s), ' + un.length + ' sans réponse, ' + k.pagesCommented + ' page(s)');
      return Promise.all([ editorial(S, from, toNext, pFrom), rubriques(S), views(S, from, to), likes(tp, S) ]).then(function(res){
        if (!alive()) return;
        var v = res[2], lk = res[3];
        // Consignes phares : fiches du périmètre présentes dans le classement du site. À partir de 12,
        // le haut du classement est exact (une fiche absente a moins de vues) ; en dessous, la liste
        // est partielle et le comptage fiche par fiche est proposé (probePeople). Jamais remplacée
        // par une autre mesure.
        var vl = v.list; S.viewsPartial = vl.length < 12;
        showViews(S, vl, vl.length >= 12 ? 'Source : statistiques de consultation Confluence.'
          : vl.length ? 'Liste partielle : ' + vl.length + ' fiche(s) du périmètre seulement figurent parmi les pages les plus consultées du site.'
          : v.ok ? 'Aucune fiche du périmètre ne figure parmi les pages les plus consultées du site.'
          : 'Classement des pages les plus consultées indisponible sur cette instance.',
          vl.length >= 12 ? '' : vl.length ? ' - liste partielle' : ' - classement indisponible ou sans fiche du périmètre');
        // J'aime.
        if (lk) {
          var ll = lk.filter(function(x){ return x.n > 0; }).sort(function(a, b){ return b.n - a.n; });
          $('lnote').textContent = 'Parmi les fiches les plus commentées de la période.';
          $('likes').innerHTML = bars(ll, ll.length ? ll[0].n : 1, true); S.likes = ll;
        } else { $('lnote').textContent = 'Nombre de « J\'aime » indisponible via l\'API sur cette instance.'; $('likes').innerHTML = ''; S.likes = []; }
        // Fiches à revoir : actives (commentées / consultées) et non modifiées depuis 12 mois.
        var lim = addDays(new Date(), -365), stale = [], xs = 0;
        Object.keys(S.pages).forEach(function(pk){ var p = S.pages[pk], m = S.meta[p.id]; if (!m || !m.lu || !(new Date(m.lu) < lim)) return; if ((S.lastOf[p.id] || {}).x) { xs++; return; } stale.push({ k: p.k, url: p.url, n: p.n, lu: m.lu.slice(0, 10) }); });
        stale.sort(function(a, b){ return b.n - a.n; }); S.stale = stale;
        $('snote').textContent = xs ? xs + ' fiche(s) écartée(s) : un offreur ou un référent technique y a apporté la dernière réponse.' : '';
        $('stale').innerHTML = stale.length ? '<table><tr><th>Fiche</th><th>Dernière mise à jour</th><th>Commentaires</th></tr>' + stale.slice(0, 60).map(function(s){
            return '<tr><td><a href="' + esc(s.url) + '" target="_blank" title="' + esc(s.k) + '">' + esc(s.k) + '</a></td><td><span class="tag">' + fr(s.lu) + '</span></td><td>' + s.n + '</td></tr>'; }).join('') + '</table>'
          : '<p class="note">Aucune fiche active à revoir sur la période. 👍</p>';
        renderKpis(S);
        var k = S.k;
        last = { done: true, from: from, to: to, base: base, truncated: truncated, scope: scopeNames(), people: [], k: k, expertNote: S.xnote,
          days: S.days.map(function(d){ return { d: d.label, c: d.c, r: d.r, cr: d.cr, up: d.up }; }),
          unanswered: S.un.slice(0, 500), topPages: topOf(S.pages, 100).map(function(p){ var m = S.meta[p.id] || {}; return { k: p.k, n: p.n, url: p.url, lu: txt(m.lu).slice(0, 10), rub: m.rub || '', likes: (S.likesMap || {})[p.id] }; }),
          topUsers: topOf(S.users, 100), views: S.views, viewsSource: S.viewsSource, likes: S.likes,
          newPages: S.newPages || [], stale: S.stale, rubriques: S.rub || [], heat: S.heat };
        $('st').textContent = all.length + ' commentaire(s) du ' + fr(from) + ' au ' + fr(to) + (truncated ? ' (limite atteinte)' : '') + ' · ' + Math.round((Date.now() - t0) / 100) / 10 + ' s';
        probePeople(S, from, to, alive);
      });
    }).catch(function(e){
      if (!alive()) return;
      $('st').textContent = 'Erreur : ' + e.message;
      log('[DASH] Échec du chargement : ' + e.message);
    });
  }

  // Activité éditoriale + comparaisons + fiches > 12 mois (comptages).
  function editorial(S, from, toNext, pFrom){
    var k = S.k, TYPES = 'type = page';
    SPACE_P = SPACE + SCOPE;
    var cqlNew = TYPES + ' AND created >= "' + from + '" AND created < "' + toNext + '"' + SPACE_P;
    var cqlUpd = TYPES + ' AND lastmodified >= "' + from + '" AND lastmodified < "' + toNext + '"' + SPACE_P;
    return Promise.all([
      searchAll(cqlNew, 'history,ancestors', 1000).catch(function(e){ log('[DASH] nouvelles fiches -> ' + e.message); return []; }),
      searchAll(cqlUpd, 'version', 2000).catch(function(e){ log('[DASH] fiches mises à jour -> ' + e.message); return []; }),
      searchAll('type = comment AND created >= "' + pFrom + '" AND created < "' + from + '"' + SPACE, 'container', P.max)
        .then(function(l){ return l.length >= P.max ? null : inScope(l, S.meta).then(function(x){ return x.length; }); }).catch(function(){ return null; }),
      count(TYPES + ' AND created >= "' + pFrom + '" AND created < "' + from + '"' + SPACE_P),
      count(TYPES + ' AND lastmodified >= "' + pFrom + '" AND lastmodified < "' + from + '"' + SPACE_P),
      count('type = page AND lastmodified < now("-52w")' + SPACE_P)
    ]).then(function(r){
      var dm = {}; S.days.forEach(function(d){ dm[d.label] = d; });
      r[0].forEach(function(p){ var d = dm[fr(txt(p.history && p.history.createdDate).slice(0, 10))]; if (d) d.cr++; });
      r[1].forEach(function(p){ var d = dm[fr(txt(p.version && p.version.when).slice(0, 10))]; if (d) d.up++; });
      k.created = r[0].length; k.updated = r[1].length; k.prevComments = r[2]; k.prevCreated = r[3]; k.prevUpdated = r[4]; k.stale12 = r[5];
      S.newPages = r[0].map(function(p){ var h = p.history || {};
        return { k: txt(p.title), url: p._links && p._links.webui ? base + p._links.webui : '', by: txt(h.createdBy && h.createdBy.displayName), date: txt(h.createdDate).slice(0, 10), rub: rubOf(p) }; })
        .sort(function(a, b){ return a.date < b.date ? 1 : -1; });
      $('edit').innerHTML = dayChart(S.days, [{key:'cr', name:'fiche(s) créée(s)', color:'#22C55E'}, {key:'up', name:'fiche(s) mise(s) à jour', color:'#0088CE'}], false);
      $('newp').innerHTML = S.newPages.length ? '<table><tr><th>Fiche</th><th>Rubrique</th><th>Auteur</th><th>Créée le</th></tr>' + S.newPages.slice(0, 100).map(function(p){
          return '<tr><td><a href="' + esc(p.url) + '" target="_blank" title="' + esc(p.k) + '">' + esc(p.k) + '</a></td><td>' + esc(p.rub) + '</td><td>' + esc(p.by) + '</td><td>' + fr(p.date) + '</td></tr>'; }).join('') + '</table>'
        : '<p class="note">Aucune nouvelle fiche sur la période.</p>';
      log('[DASH] éditorial : ' + k.created + ' créée(s), ' + k.updated + ' mise(s) à jour, ' + k.stale12 + ' fiche(s) > 12 mois ; période préc. : ' + k.prevComments + ' comm., ' + k.prevCreated + ' créées');
      renderKpis(S);
    });
  }

  // Commentaires par rubrique (page de départ dont dépend la fiche, lue par inScope).
  function rubriques(S){
    var m = {};
    Object.keys(S.pages).forEach(function(pk){ var p = S.pages[pk], r = (S.meta[p.id] || {}).rub || '(non classée)'; m[r] = (m[r] || 0) + p.n; });
    var list = Object.keys(m).map(function(k){ return { k: k, n: m[k] }; }).sort(function(a, b){ return b.n - a.n; });
    if (list.length > 8) { var rest = list.slice(7).reduce(function(s, x){ return s + x.n; }, 0); list = list.slice(0, 7).concat([{ k: 'Autres', n: rest }]); }
    S.rub = list;
    $('rub').innerHTML = donut(list);
  }

  // « J'aime » des fiches les plus commentées (API Likes ; absente sur certaines instances).
  function likes(tp, S){
    var top = tp.slice(0, 12).filter(function(p){ return p.id; });
    if (!top.length) return Promise.resolve([]);
    var map = {};
    return Promise.all(top.map(function(p){
      return get('/rest/likes/1.0/content/' + p.id + '/likes').then(function(j){
        var n = Array.isArray(j) ? j.length : (j.likes ? j.likes.length : (+j.count || 0)); map[p.id] = n; return { k: p.k, url: p.url, n: n };
      });
    })).then(function(r){ S.likesMap = map; log('[DASH] J\'aime : API OK (' + r.length + ' fiche(s))'); return r; },
      function(e){ log('[DASH] J\'aime -> ' + e.message); return null; });
  }

  // Consultations : essais d'API Confluence Analytics (journalisés pour calibrage).
  // Rend { list: fiches du périmètre, ok: un classement a bien été lu }.
  var viewTried = false;
  function showViews(S, list, note, src){
    S.views = list.slice(0, 50); S.viewsSource = 'Consultations (statistiques Confluence)' + (src || '');
    S.vnote = note; $('vnote').textContent = note;
    $('views').innerHTML = list.length ? bars(list.slice(0, 12), list[0].n, true) : '';
    if (last && last.done) { last.views = S.views; last.viewsSource = S.viewsSource; }
  }
  function views(S, from, to){
    var ok = false;
    var sp = P.space ? '&spaceKey=' + encodeURIComponent(P.space) : '';
    var cands = [
      '/rest/confanalytics/1.0/instance/topContent?limit=100&fromDate=' + from + '&toDate=' + to + sp,
      '/rest/confanalytics/1.0/content/topViewed?limit=100&fromDate=' + from + '&toDate=' + to + sp,
      '/rest/confanalytics/1.0/space/topContent?limit=100&fromDate=' + from + '&toDate=' + to + sp,
      '/rest/popular/1/stream/content?days=30&pageSize=100'
    ];
    function pick(j){
      var arr = Array.isArray(j) ? j : (j && (j.results || j.content || j.items || j.data || j.rows)) || [];
      return arr.map(function(o){
        var c = o.content || o.entity || o;
        var k = txt(c.title || o.title || o.name);
        var n = +(o.views || o.viewCount || o.count || o.total || o.value || (o.statistics && o.statistics.views) || 0);
        var u = txt((c._links && c._links.webui) || o.url || o.link);
        return { id: txt(c.id || o.contentId || o.id), k: k, n: n, url: u ? (/^https?:/.test(u) ? u : base + u) : '' };
      }).filter(function(x){ return x.k && x.n > 0 && /^\d+$/.test(x.id); });
    }
    var i = 0;
    function next(){
      if (i >= cands.length) return Promise.resolve({ list: [], ok: ok });
      var u = cands[i++];
      return get(u).then(function(j){
        var list = pick(j);
        if (!viewTried) log('[DASH] consultations ' + u.split('?')[0] + ' -> OK, ' + list.length + ' élément(s) ; clés=' + Object.keys(j || {}).slice(0, 12).join(','));
        if (!list.length) return next();
        ok = true;
        // Classement de tout le site : seules les fiches du périmètre sont gardées.
        return inScope(list.map(function(x){ return { container: { id: x.id }, v: x }; }), S.meta)
          .then(function(l){ return l.length ? { list: l.map(function(x){ return x.v; }).sort(function(a, b){ return b.n - a.n; }), ok: true } : next(); });
      }, function(e){ if (!viewTried) log('[DASH] consultations ' + u.split('?')[0] + ' -> ' + e.message); return next(); });
    }
    return next().then(function(r){ viewTried = true; return r; });
  }

  // Consultations PAR PERSONNE (suivi des TAM par les référents techniques) : module Confluence
  // Analytics, avec les droits de l'utilisateur connecté. API interne NON documentée : un premier
  // appel sur une fiche dit si elle répond ; le reste (une requête par fiche) part sur demande.
  function viewsOf(id, from, to){
    return get('/rest/confanalytics/1.0/content/viewsByUser?contentId=' + id + '&contentType=page&type=total&timezone=' + encodeURIComponent('GMT+00:00')
      + '&fromDate=' + encodeURIComponent(D(from).toISOString()) + '&toDate=' + encodeURIComponent(addDays(D(to), 1).toISOString()));
  }
  // Réponse dont la forme exacte n'est documentée nulle part : on cherche, où qu'elles soient, des
  // lignes portant un nombre de vues, puis la personne (nom affiché, à défaut identifiant technique).
  // Rend { state: 'rows' | 'empty' (aucune ligne) | 'odd' (format non reconnu), rows: [{ u: nom, key: identifiant, n }] }.
  var N_KEYS = ['views', 'viewCount', 'viewsCount', 'totalViews', 'numberOfViews', 'total', 'count', 'value'];
  var U_KEYS = ['displayName', 'fullName', 'userFullName', 'userDisplayName', 'name', 'username', 'userName', 'user'];
  function isObj(x){ return !!x && typeof x === 'object' && !Array.isArray(x); }
  function numOf(o){
    for (var i = 0; i < N_KEYS.length; i++) { var v = o[N_KEYS[i]]; if ((typeof v === 'number' || (typeof v === 'string' && /^\d+$/.test(v))) && isFinite(+v)) return +v; }
    return null;
  }
  function whoOf(o, sub){
    var r = { u: '', key: '' };
    U_KEYS.some(function(k){ var v = o[k]; if (typeof v !== 'string' || !v) return false; if (/^[0-9a-f]{32}$/i.test(v)) { r.key = r.key || v; return false; } r.u = v; return true; });
    var kv = o.userKey || (sub && (o.key || o.id)); if (typeof kv === 'string' && kv) r.key = kv;
    if (!r.u) Object.keys(o).some(function(k){ if (sub || !isObj(o[k]) || !/user|person|viewer|author|profile/i.test(k)) return false; var x = whoOf(o[k], true); r.u = x.u; r.key = r.key || x.key; return !!(x.u || x.key); });
    return r;
  }
  function pickPeople(j){
    var q = [{ v: j, d: 0 }], none = false, some = false;       // tableau vide vu / contenu non reconnu vu
    while (q.length) {
      var c = q.shift(), v = c.v;
      if (Array.isArray(v)) {
        var objs = v.filter(isObj);
        if (objs.some(function(o){ return numOf(o) !== null; }))
          return { state: 'rows', rows: objs.map(function(o){ var w = whoOf(o, false); return { u: w.u, key: w.key, n: numOf(o) || 0 }; }).filter(function(x){ return x.n > 0; }) };
        if (v.length) some = true; else none = true;
      }
      if (c.d < 4) (Array.isArray(v) ? v.slice(0, 3) : Object.keys(v || {}).map(function(k){ return v[k]; })).forEach(function(x){ if (x && typeof x === 'object') q.push({ v: x, d: c.d + 1 }); });
    }
    var nested = isObj(j) && Object.keys(j).some(function(k){ return isObj(j[k]) && Object.keys(j[k]).length; });
    return { state: some || (nested && !none) ? 'odd' : 'empty', rows: [] };
  }
  // Forme d'une réponse pour le journal : noms de champs et types, JAMAIS de valeur. Un nom de champ
  // hors vocabulaire technique est masqué (une réponse indexée par personne y mettrait des noms).
  function shapeOf(v, d){
    if (Array.isArray(v)) return '[' + v.length + (v.length ? ' x ' + shapeOf(v[0], d + 1) : '') + ']';
    if (!isObj(v)) return v === null ? 'null' : typeof v;
    if (d > 4) return '{…}';
    return '{' + Object.keys(v).slice(0, 12).map(function(k){
      return (/^(?:views?|users?|by|name|full|display|key|id|count|total|value|number|of|date|last|first|viewed|at|version|content|page|type|title|results?|items?|data|rows?|start|limit|size|links?|url|avatar|picture|profile|person|viewer|email|unique|period|error|message|status|space|author|anonymous|deleted|active|is|has|next|more|details?|hits?|contributors?|readers?|visitors?|account|login|mail|hidden|enabled|external|known)+$/i.test(k) ? k : '<champ masqué>') + ':' + shapeOf(v[k], d + 1);
    }).join(',') + '}';
  }
  function probePeople(S, from, to, alive){
    var cql = 'type = page' + SPACE + SCOPE;
    Promise.all([ get('/rest/api/content/search?limit=1&cql=' + encodeURIComponent(cql + ' ORDER BY lastmodified DESC')), count(cql) ]).then(function(r){
      var p0 = (r[0].results || [])[0], total = r[1];
      if (!alive() || !p0) return;
      return viewsOf(txt(p0.id), from, to).then(function(j){
        log('[DASH] consultations par personne -> OK ; forme=' + shapeOf(j, 0).slice(0, 350));
        if (!alive()) return;
        var idle = (total === null ? 'Fiches du périmètre à interroger' : total > P.viewMax ? P.viewMax + ' fiches à interroger sur les ' + total + ' du périmètre (les plus consultées, commentées et récemment modifiées)' : total + ' fiche(s) du périmètre à interroger') + '.';
        function ready(ko){ progress(S); tell(S, ko, idle); $('pgo').hidden = false; $('vgo').hidden = !S.viewsPartial; }
        ready('');
        // Un seul comptage alimente les deux encarts (consignes phares et personnes).
        $('pgo').onclick = $('vgo').onclick = function(){
          $('pgo').hidden = $('vgo').hidden = true; tell(S, '', idle); progress(S, 'Lecture de la liste des fiches…');
          pagesToRead(S, cql).then(function(pages){ if (alive()) return loadPeople(S, pages, total, from, to, alive); })
            .catch(function(e){ log('[DASH] comptage des vues -> ' + e.message); if (alive()) ready('Comptage impossible (' + e.message + ').'); });
        };
      });
    }).catch(function(e){
      log('[DASH] consultations par personne -> ' + e.message);
      if (alive()) $('pnote').textContent = 'Consultations par personne indisponibles sur cette instance (' + e.message + ') : module de statistiques absent, ou droits insuffisants.';
    });
  }
  // Avancement du comptage, affiché dans CHAQUE encart qu'il va remplir, donc toujours là où l'on a
  // cliqué. Sans total : barre animée (durée inconnue) ; sans texte : masqué. Jamais exporté (.noexp).
  function progress(S, text, done, total){
    ['pprog', 'vprog'].forEach(function(id){
      var p = $(id), bar = p.lastChild;
      p.hidden = !text || (id === 'vprog' && !S.viewsPartial);
      p.firstChild.textContent = text || '';
      if (total) { bar.max = total; bar.value = done; } else bar.removeAttribute('value');
    });
  }
  // Comptage impossible ou sans résultat (ko) : dit dans les deux encarts. « Consignes phares » garde
  // son constat de départ ; l'encart des personnes ajoute rest.
  function tell(S, ko, rest){
    $('pnote').textContent = [ko, rest].filter(Boolean).join(' ');
    if (S.viewsPartial) $('vnote').textContent = [S.vnote, ko].filter(Boolean).join(' ');
  }
  // Fiches à interroger, P.viewMax au plus : d'abord celles qu'on sait consultées ou commentées
  // (une consigne phare peut être ancienne), puis les plus récemment modifiées.
  function pagesToRead(S, cql){
    var out = [], seen = {};
    function add(id, k, url){ if (/^\d+$/.test(id) && !seen[id] && out.length < P.viewMax) { seen[id] = 1; out.push({ id: id, k: k, url: url }); } }
    (S.views || []).forEach(function(x){ add(txt(x.id), x.k, x.url); });
    topOf(S.pages, P.viewMax).forEach(function(x){ add(txt(x.id), x.k, x.url); });
    return searchAll(cql + ' ORDER BY lastmodified DESC', '', P.viewMax).then(function(l){
      l.forEach(function(p){ add(txt(p.id), txt(p.title), p._links && p._links.webui ? base + p._links.webui : ''); });
      return out;
    });
  }
  var ANON = '?';
  // Identifiants techniques -> noms affichés (API Confluence documentée), 3 requêtes à la fois.
  function names(who, alive){
    var l = Object.keys(who).filter(function(k){ return !who[k].k && who[k].key; }).slice(0, 500), i = 0;
    function one(){
      if (i >= l.length || !alive()) return Promise.resolve();
      var w = who[l[i++]];
      return get('/rest/api/user?key=' + encodeURIComponent(w.key)).then(function(u){ w.k = txt(u.displayName || u.username); }, function(){}).then(one);
    }
    return Promise.all([one(), one(), one()]);
  }
  // Rien de nominatif : une seule requête sur les vues par date, pour savoir (journal) si Confluence
  // compte bien des vues sur cette fiche.
  function diagViews(p, from, to){
    return get('/rest/confanalytics/1.0/content/viewsByDate?contentId=' + p.id + '&contentType=page&type=total&period=week&timezone=' + encodeURIComponent('GMT+00:00')
      + '&fromDate=' + encodeURIComponent(D(from).toISOString()) + '&toDate=' + encodeURIComponent(addDays(D(to), 1).toISOString()))
      .then(function(j){ log('[DASH] vues par date (contrôle) -> OK ; ' + (pickPeople(j).rows.length ? 'des vues existent' : 'aucune vue lisible') + ' ; forme=' + shapeOf(j, 0).slice(0, 350)); },
            function(e){ log('[DASH] vues par date (contrôle) -> ' + e.message); });
  }
  function loadPeople(S, pages, total, from, to, alive){
    var who = {}, byPage = [], i = 0, done = 0, ko = 0, odd = 0, empty = 0, read = 0, stop = false;
    function worker(){
      if (i >= pages.length || stop || !alive()) return Promise.resolve();
      var p = pages[i++];
      return viewsOf(p.id, from, to).then(function(j){
        var r = pickPeople(j), l = r.rows, n = 0, here = {};
        if (r.state !== 'empty' && !read && !odd) log('[DASH] consultations par personne : 1re réponse non vide ' + (r.state === 'odd' ? 'NON RECONNUE' : 'lue') + ', forme=' + shapeOf(j, 0).slice(0, 350));
        if (r.state === 'empty') empty++; else if (r.state === 'odd') odd++; else read++;
        l.forEach(function(x){
          var id = x.key || x.u || ANON; n += x.n;
          var w = who[id] || (who[id] = { k: x.u, key: x.key, n: 0, p: 0 });
          w.k = w.k || x.u; w.n += x.n; if (!here[id]) { here[id] = 1; w.p++; }
        });
        if (n) byPage.push({ id: p.id, k: p.k, n: n, u: Object.keys(here).length, url: p.url });
        if (odd >= 20 && !read) stop = true;      // format inconnu : inutile d'interroger toutes les fiches
      }, function(){ ko++; }).then(function(){
        done++; if (alive()) progress(S, 'Comptage des vues… ' + done + ' / ' + pages.length + ' fiches', done, pages.length);
        return worker();
      });
    }
    // Trois requêtes à la fois au plus : ne pas charger le serveur Confluence.
    return Promise.all([worker(), worker(), worker()]).then(function(){
      if (!alive()) return;
      byPage.sort(function(a, b){ return b.n - a.n; });
      log('[DASH] consultations par personne : ' + Object.keys(who).length + ' personne(s), ' + pages.length + ' fiche(s), ' + read + ' lue(s), ' + empty + ' vide(s), ' + odd + ' non reconnue(s), ' + ko + ' échec(s)');
      var lim = (total > pages.length ? ' (sur ' + total + ')' : '') + ', du ' + fr(from) + ' au ' + fr(to) + (ko ? ' — ' + ko + ' fiche(s) non lue(s) : chiffres partiels' : '') + '.';
      if (!byPage.length) {
        // Jamais « 0 personne » présenté comme un résultat : on dit pourquoi rien n'a pu être lu.
        progress(S);
        tell(S, odd ? 'Confluence répond, mais dans un format que Biblio-Tech ne reconnaît pas encore : consultations non affichées. Transmettez les lignes [DASH] du journal pour l\'adapter.'
          : ko >= pages.length ? 'Aucune des ' + pages.length + ' fiches n\'a pu être lue : consultations non affichées.'
          : 'Confluence n\'a transmis aucune consultation nominative pour ' + (pages.length - ko) + ' fiche(s)' + lim + ' Cela ne veut pas dire qu\'elles n\'ont pas été consultées : droits insuffisants sur les statistiques ou noms masqués par Confluence, le plus souvent.');
        $('people').innerHTML = '';
        return ko >= pages.length ? null : diagViews(pages[0], from, to);
      }
      // Remplace le classement du site, sauf si celui-ci était déjà exact. Affiché sans attendre les
      // noms des personnes, dont il n'a pas besoin.
      if (S.viewsPartial) {
        showViews(S, byPage, 'Vues comptées sur ' + pages.length + ' fiche(s) du périmètre' + lim, total > pages.length || ko ? ' - comptage partiel' : '');
        S.viewsPartial = false;
      }
      progress(S, 'Recherche des noms des personnes…');
      return names(who, alive).then(function(){
        if (!alive()) return;
        progress(S);
        var anon = who[ANON]; if (anon) anon.k = 'Personnes non identifiées par Confluence';
        var list = Object.keys(who).map(function(k){ var w = who[k]; return { k: w.k || w.key, n: w.n, p: w.p }; }).sort(function(a, b){ return b.n - a.n; });
        var np = list.length - (anon ? 1 : 0);
        $('pnote').textContent = (np ? np + ' personne(s)' + (anon ? ' et des vues sans nom' : '') : 'Vues sans nom (masqué par Confluence)') + ' sur ' + pages.length + ' fiche(s) du périmètre' + lim;
        $('people').innerHTML = '<table><tr><th>Personne</th><th>Vues</th><th>Fiches différentes consultées</th></tr>' + list.slice(0, 500).map(function(w){
            return '<tr><td>' + esc(w.k) + '</td><td>' + w.n + '</td><td>' + w.p + '</td></tr>'; }).join('') + '</table>';
        if (last && last.done) last.people = list.slice(0, 2000);
      });
    });
  }

  // ---------- export « page HTML » autonome ----------
  // Encarts déjà rendus (clonés, nettoyés) + données + moteur d'édition (btExportApp) dans un
  // seul fichier, sans bibliothèque externe. Les téléchargements étant bloqués dans ce WebView,
  // la page est confiée à l'hôte (message EXPORTHTML:) qui l'écrit dans Téléchargements.
  function exportHtml(){
    if (!last || !last.done) { $('st').textContent = 'Rien à exporter : attendez la fin du chargement.'; return; }
    var blocks = [];
    function san(root){
      Array.prototype.forEach.call(root.querySelectorAll('.noexp,script,iframe,object,embed,foreignObject,link,meta,style,form,input'), function(e){ e.remove(); });
      Array.prototype.forEach.call(root.querySelectorAll('*'), function(e){
        Array.prototype.slice.call(e.attributes).forEach(function(a){ if (/^on/i.test(a.name) || a.name === 'contenteditable') e.removeAttribute(a.name); });
        if (e.tagName === 'A') {
          if (!/^https:\/\//i.test(e.getAttribute('href') || '')) e.removeAttribute('href');
          e.setAttribute('target', '_blank'); e.setAttribute('rel', 'noopener noreferrer');
        }
      });
      return root;
    }
    function add(id, title, nodes, w){
      var s = document.createElement('section'); s.className = 'bk card'; s.setAttribute('data-id', id); s.setAttribute('data-w', w);
      var h = document.createElement('h2'); h.className = 'bk-t'; h.textContent = title; s.appendChild(h);
      var b = document.createElement('div'); b.className = 'bk-b'; nodes.forEach(function(n){ b.appendChild(n); }); s.appendChild(b);
      blocks.push(san(s).outerHTML);
    }
    add('kpis', 'Indicateurs clés', [$('kpis').cloneNode(true)], 6);
    Array.prototype.forEach.call(document.querySelectorAll('main .card'), function(c, i){
      var k = c.cloneNode(true), h = k.querySelector('h2'), note = h && h.querySelector('.note'), nt = note ? note.textContent.replace(/^\s*—\s*/, '') : '', nodes = [];
      if (note) note.remove();
      var title = h ? h.textContent.trim() : 'Encart';
      if (h) h.remove();
      if (nt) { var p = document.createElement('p'); p.className = 'note'; p.textContent = nt; nodes.push(p); }
      Array.prototype.slice.call(k.childNodes).forEach(function(n){ nodes.push(n); });
      var idEl = c.querySelector('div[id]');
      add(idEl ? idEl.id : 'bloc' + i, title, nodes, c.parentNode.classList.contains('two') ? 3 : 6);
    });
    // JSON dans un <script type="application/json"> : « < » échappé (pas de sortie du bloc).
    var data = JSON.stringify(last).replace(/</g, '\\u003c').replace(/\u2028/g, '\\u2028').replace(/\u2029/g, '\\u2029');
    var sub = 'Du ' + fr(last.from) + ' au ' + fr(last.to) + ' · exporté le ' + new Date().toLocaleString('fr-FR') + (P.ver ? ' · Biblio-Tech ' + P.ver : '') + (last.truncated ? ' · limite de chargement atteinte' : '') + ' · périmètre : ' + last.scope.join(', ');
    var html = '<!doctype html>\n<html lang="fr"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
      + '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; style-src \'unsafe-inline\'; script-src \'unsafe-inline\'; img-src data: blob:">'
      + '<title>' + esc('Biblio-Tech · Tableau de bord TAM du ' + fr(last.from) + ' au ' + fr(last.to)) + '</title><style>'
      + ':root{' + VD + '} @media (prefers-color-scheme: light){:root:not([data-theme=dark]){' + VL + '}} :root[data-theme=light]{' + VL + '}'
      + CSS + EXPORT_CSS + '</style></head><body>'
      + '<header class="top"><div><h1 id="ttl">📊 Tableau de bord Biblio-Tech · TAM</h1><div class="sub">' + esc(sub) + '</div></div><div class="tb" id="tb"></div></header>'
      + '<main id="grid">' + blocks.join('') + '</main>'
      + '<script type="application/json" id="bt-data">' + data + '</' + 'script>'
      + '<script>(' + btExportApp.toString() + ')();</' + 'script></body></html>';
    $('st').textContent = 'Export de la page HTML en cours…';
    log('EXPORTHTML:' + last.from + '|' + last.to + '|' + html);
  }

  var EXPORT_CSS = `
    header.top{justify-content:space-between} header.top h1{font-size:19px} .sub{color:var(--mut);margin-top:3px}
    .tb{display:flex;gap:8px;flex-wrap:wrap;align-items:center}
    #grid{grid-template-columns:repeat(6,minmax(0,1fr))}
    .bk{grid-column:span 6;position:relative} .bk[data-w="2"]{grid-column:span 2} .bk[data-w="3"]{grid-column:span 3} .bk[data-w="4"]{grid-column:span 4}
    @media (max-width:950px){.bk[data-w]{grid-column:span 6}}
    .bk[hidden],.kpi[hidden]{display:none!important}
    .bk-t{font-size:14px;margin:0 0 10px;font-weight:600;padding-right:170px}
    .bk-tools{position:absolute;top:8px;right:10px;display:flex;gap:4px;align-items:center;opacity:0;transition:opacity .15s}
    .bk:hover .bk-tools,.editing .bk-tools{opacity:1}
    .bk-tools button{padding:2px 8px;font-size:11px}
    .ed{display:none!important} .editing .ed{display:inline-block!important}
    .editing .bk{outline:1px dashed var(--acc);outline-offset:2px}
    .bk-grip{cursor:grab;padding:0 6px;color:var(--mut);user-select:none;font-size:16px}
    .bk.drag{opacity:.35}
    .bk.over-b{box-shadow:-5px -5px 0 var(--acc2)} .bk.over-a{box-shadow:5px 5px 0 var(--acc2)}
    [contenteditable]{outline:1px dotted var(--mut);border-radius:4px;cursor:text}
    .note-txt{min-height:60px;white-space:pre-wrap;font-size:14px;line-height:1.5}
    .editing .note-txt:empty::before{content:'Saisissez votre texte…';color:var(--mut)}
    .kpi{position:relative} .kpi-x{position:absolute;top:4px;right:4px;padding:0 6px!important;font-size:11px}
    .addwrap{position:relative;display:inline-block}
    #addm{position:absolute;right:0;top:115%;z-index:5;background:var(--card);border:1px solid var(--line);border-radius:8px;padding:6px;min-width:280px;max-height:70vh;overflow:auto;box-shadow:0 8px 24px rgba(0,0,0,.3)}
    #addm button{display:block;width:100%;text-align:left;border-radius:6px;margin:2px 0} #addm p{margin:6px;color:var(--mut)}
    .toast{position:fixed;bottom:18px;left:50%;transform:translateX(-50%);background:var(--card);border:1px solid var(--acc);border-radius:8px;padding:8px 16px;z-index:60}
    .pres{position:fixed;inset:0;z-index:50;background:var(--bg);display:flex;flex-direction:column;justify-content:center;padding:4vh 5vw;cursor:pointer}
    .pres .bk{font-size:17px;max-height:88vh;overflow:auto;outline:none} .pres .bk-t{font-size:28px;padding-right:0;margin-bottom:18px}
    .pres .scroll{max-height:none} .pres .kpi b{font-size:38px} .pres svg{max-height:62vh} .pres svg[style*="height"]{height:52vh!important}
    .pres svg[width="220"]{width:340px;height:340px} .pres td{max-width:900px}
    .pres-f{position:fixed;bottom:12px;right:22px;color:var(--mut);font-size:12px}
    @media print{
      *{-webkit-print-color-adjust:exact;print-color-adjust:exact}
      header.top{position:static} .tb,.bk-tools,.kpi-x,.toast{display:none!important}
      .scroll{max-height:none;overflow:visible} .bk{break-inside:avoid} td{white-space:normal}
    }
  `;

  // Moteur de la page exportée (sérialisé par toString : aucune variable extérieure ici).
  function btExportApp(){
    var D = document, dirty = false, data = {};
    function $(s, r){ return (r || D).querySelector(s); }
    function $$(s, r){ return Array.prototype.slice.call((r || D).querySelectorAll(s)); }
    try { data = JSON.parse($('#bt-data').textContent); } catch(e){}
    var grid = $('#grid'), WS = [2, 3, 4, 6], WL = { 2: '⅓', 3: '½', 4: '⅔', 6: 'Pleine' };
    function el(tag, cls, text){ var e = D.createElement(tag); if (cls) e.className = cls; if (text !== undefined) e.textContent = text; return e; }
    function btn(label, title, fn, cls){ var b = el('button', cls, label); b.type = 'button'; if (title) b.title = title; b.onclick = function(ev){ ev.stopPropagation(); fn(b); }; return b; }
    function editing(){ return D.body.classList.contains('editing'); }
    function touch(){ dirty = true; }
    function toast(m){ var t = el('div', 'toast', m); D.body.appendChild(t); setTimeout(function(){ t.remove(); }, 3500); }
    function name(bk){ var t = $('.bk-t', bk); return (t ? t.textContent.trim() : '') || 'Encart'; }
    function fileBase(){ return 'Biblio-Tech tableau de bord ' + (data.from || '') + ' au ' + (data.to || ''); }
    function save(blob, fname){
      var a = el('a'); a.href = URL.createObjectURL(blob); a.download = fname.replace(/[\\\/:*?"<>|\u0000-\u001f]+/g, '-').slice(0, 150);
      D.body.appendChild(a); a.click(); setTimeout(function(){ URL.revokeObjectURL(a.href); a.remove(); }, 2000);
    }

    // --- outils de chaque encart ---
    function tools(bk){
      $$('.bk-tools', bk).forEach(function(t){ t.remove(); });
      $$('.kpi-x', bk).forEach(function(t){ t.remove(); });
      var t = el('div', 'bk-tools'), g = el('span', 'bk-grip ed', '⠿');
      g.title = 'Glisser pour déplacer l\'encart';
      g.onmousedown = function(){ bk.draggable = true; };
      t.appendChild(g);
      t.appendChild(btn('↔ ' + WL[bk.getAttribute('data-w')], 'Largeur de l\'encart (⅓, ½, ⅔, pleine)', function(b){
        var w = WS[(WS.indexOf(+bk.getAttribute('data-w')) + 1) % WS.length]; bk.setAttribute('data-w', w); b.textContent = '↔ ' + WL[w]; touch(); }, 'ed'));
      if ($('.bk-b svg, .bk-b .row', bk)) t.appendChild(btn('PNG', 'Enregistrer en image (pour PowerPoint)', function(){ png(bk); }));
      if ($('.bk-b table, .bk-b .row, .bk-b .kpi', bk)) t.appendChild(btn('CSV', 'Enregistrer les données de l\'encart (Excel, Power BI)', function(){ csv(bk); }));
      t.appendChild(btn('✕', 'Retirer l\'encart (il reste disponible dans « + Ajouter »)', function(){
        if (bk.classList.contains('bk-note')) bk.remove(); else bk.hidden = true; touch(); }, 'ed'));
      bk.insertBefore(t, bk.firstChild);
      $$('.kpi', bk).forEach(function(k){ k.appendChild(btn('✕', 'Retirer cet indicateur', function(){ k.hidden = true; touch(); }, 'kpi-x ed')); });
    }

    // --- glisser-déposer (poignée ⠿) ---
    var dragged = null;
    function clearOver(){ $$('.over-a,.over-b').forEach(function(b){ b.classList.remove('over-a', 'over-b'); }); }
    grid.addEventListener('dragstart', function(e){
      var b = e.target.closest && e.target.closest('.bk');
      if (!b || !editing()) { e.preventDefault(); return; }
      dragged = b; b.classList.add('drag'); e.dataTransfer.effectAllowed = 'move';
      try { e.dataTransfer.setData('text/plain', b.getAttribute('data-id')); } catch(x){}
    });
    grid.addEventListener('dragend', function(){ if (dragged) { dragged.classList.remove('drag'); dragged.draggable = false; } dragged = null; clearOver(); });
    function target(e){
      var b = e.target.closest && e.target.closest('.bk'); if (!b || b === dragged || b.parentNode !== grid) return null;
      var r = b.getBoundingClientRect();
      return { b: b, after: (e.clientX - r.left) / r.width + (e.clientY - r.top) / r.height > 1 };
    }
    grid.addEventListener('dragover', function(e){
      if (!dragged) return; e.preventDefault(); clearOver();
      var t = target(e); if (t) t.b.classList.add(t.after ? 'over-a' : 'over-b');
    });
    grid.addEventListener('drop', function(e){
      if (!dragged) return; e.preventDefault();
      var t = target(e); clearOver();
      if (t) { grid.insertBefore(dragged, t.after ? t.b.nextSibling : t.b); touch(); }
    });
    grid.addEventListener('input', touch);
    D.addEventListener('mouseup', function(){ if (!dragged) $$('.bk[draggable=true]').forEach(function(b){ b.draggable = false; }); });

    // --- mode édition ---
    var bEdit, bAdd, bTheme, menu = null;
    function setEdit(on){
      D.body.classList.toggle('editing', on);
      bEdit.textContent = on ? '✓ Terminer la mise en page' : '✎ Modifier la mise en page';
      $$('.bk-t, #ttl, .note-txt').forEach(function(e){ if (on) e.setAttribute('contenteditable', 'plaintext-only'); else e.removeAttribute('contenteditable'); });
      if (!on) closeMenu();
    }
    function closeMenu(){ if (menu) { menu.remove(); menu = null; } }
    function openMenu(){
      if (menu) { closeMenu(); return; }
      menu = el('div'); menu.id = 'addm';
      menu.appendChild(btn('📝 Note de texte libre', 'Encart de commentaire ou de conclusion', function(){
        var s = el('section', 'bk card bk-note'); s.setAttribute('data-id', 'note-' + Date.now()); s.setAttribute('data-w', '6');
        var h = el('h2', 'bk-t', 'Note'), b = el('div', 'bk-b'), tx = el('div', 'note-txt');
        b.appendChild(tx); s.appendChild(h); s.appendChild(b); grid.insertBefore(s, grid.firstChild.nextSibling);
        tools(s); setEdit(true); touch(); closeMenu(); tx.focus(); s.scrollIntoView({ block: 'center' });
      }));
      var hb = $$('.bk[hidden]'), hk = $$('.kpi[hidden]');
      menu.appendChild(el('p', '', hb.length || hk.length ? 'Encarts retirés :' : 'Aucun encart retiré.'));
      hb.forEach(function(b){ menu.appendChild(btn('＋ ' + name(b), 'Réafficher cet encart', function(){ b.hidden = false; touch(); closeMenu(); b.scrollIntoView({ block: 'center' }); })); });
      hk.forEach(function(k){ var l = $('span', k); menu.appendChild(btn('＋ Indicateur : ' + (l ? l.textContent : ''), 'Réafficher cet indicateur', function(){ k.hidden = false; touch(); closeMenu(); })); });
      bAdd.parentNode.appendChild(menu);
    }
    D.addEventListener('click', function(e){ if (menu && !e.target.closest('.addwrap')) closeMenu(); });

    // --- thème (auto / clair / sombre), conservé à l'enregistrement ---
    var TH = ['', 'light', 'dark'], THL = { '': 'Auto', light: 'Clair', dark: 'Sombre' };
    function themeLabel(){ bTheme.textContent = '◐ Thème : ' + THL[D.documentElement.getAttribute('data-theme') || '']; }

    // --- enregistrer la page avec sa mise en page ---
    function savePage(){
      var was = editing(); if (was) setEdit(false); closeMenu();
      var html = '<!doctype html>\n' + D.documentElement.outerHTML;
      if (was) setEdit(true);
      save(new Blob([html], { type: 'text/html;charset=utf-8' }), fileBase() + ' (mise en page).html');
      dirty = false; toast('Page enregistrée dans Téléchargements : rouvrez ce nouveau fichier pour retrouver la mise en page.');
    }
    window.addEventListener('beforeunload', function(e){ if (dirty) { e.preventDefault(); e.returnValue = ''; } });

    // --- présentation : un encart par écran ---
    function present(){
      var list = $$('.bk').filter(function(b){ return !b.hidden; }); if (!list.length) return;
      if (editing()) setEdit(false);
      var ov = el('div', 'pres'), i = 0;
      function show(){
        ov.innerHTML = ''; var c = list[i].cloneNode(true);
        $$('.bk-tools,.kpi-x', c).forEach(function(x){ x.remove(); });
        c.removeAttribute('draggable');
        ov.appendChild(c); ov.appendChild(el('div', 'pres-f', (i + 1) + ' / ' + list.length + '  ·  ← → ou clic pour naviguer  ·  Échap pour quitter'));
      }
      function go(n){ i = Math.max(0, Math.min(list.length - 1, n)); show(); }
      function key(e){
        if (e.key === 'ArrowRight' || e.key === 'PageDown' || e.key === ' ' || e.key === 'Enter') { go(i + 1); e.preventDefault(); }
        else if (e.key === 'ArrowLeft' || e.key === 'PageUp' || e.key === 'Backspace') { go(i - 1); e.preventDefault(); }
        else if (e.key === 'Home') go(0); else if (e.key === 'End') go(list.length - 1);
        else if (e.key === 'Escape') close();
      }
      function fsc(){ if (!D.fullscreenElement && ov.isConnected) close(); }
      function close(){
        D.removeEventListener('keydown', key); D.removeEventListener('fullscreenchange', fsc); ov.remove();
        if (D.fullscreenElement && D.exitFullscreen) D.exitFullscreen().catch(function(){});
      }
      ov.onclick = function(e){ if (e.target.closest('a')) return; go(i + 1 < list.length ? i + 1 : 0); };
      D.addEventListener('keydown', key);
      D.body.appendChild(ov); show();
      if (ov.requestFullscreen) ov.requestFullscreen().then(function(){ D.addEventListener('fullscreenchange', fsc); }, function(){});
    }

    // --- image PNG d'un encart (graphique SVG ou liste à barres) ---
    function fg(){ return getComputedStyle(D.body).color; }
    function canvasOut(cv, bk){ try { cv.toBlob(function(b){ if (b) save(b, name(bk) + '.png'); else toast('Image impossible.'); }, 'image/png'); } catch(e){ toast('Image impossible : ' + e.message); } }
    function png(bk){
      var pad = 20, bg = getComputedStyle(bk).backgroundColor, cv = el('canvas'), x = cv.getContext('2d'), s = 2;
      var sv = $('.bk-b svg', bk);
      if (!sv) return pngRows(bk);
      var r = sv.getBoundingClientRect(), k = sv.cloneNode(true), o = $$('*', sv), c = $$('*', k);
      // Les couleurs viennent de variables CSS : on les fige dans l'image.
      o.forEach(function(e, i){
        var cs = getComputedStyle(e), t = c[i];
        if (e.tagName === 'text') { t.setAttribute('fill', cs.fill); t.setAttribute('font-size', cs.fontSize); t.setAttribute('font-family', 'Segoe UI, sans-serif'); t.removeAttribute('style'); }
        else if (e.tagName === 'line') { t.setAttribute('stroke', cs.stroke); t.removeAttribute('style'); }
      });
      k.setAttribute('xmlns', 'http://www.w3.org/2000/svg'); k.setAttribute('width', r.width); k.setAttribute('height', r.height); k.removeAttribute('style');
      var leg = $$('.bk-b i', bk).filter(function(i){ return i.style.background; }).map(function(i){ return { c: getComputedStyle(i).backgroundColor, t: i.parentNode.textContent.replace(/\s+/g, ' ').trim() }; });
      var Wd = Math.max(Math.ceil(r.width) + 2 * pad, 480), lines = [], row = [], lx = 0;
      x.font = '13px Segoe UI, sans-serif';
      leg.forEach(function(L){ var w = 36 + x.measureText(L.t).width; if (lx + w > Wd - 2 * pad && row.length) { lines.push(row); row = []; lx = 0; } row.push({ L: L, x: lx }); lx += w; });
      if (row.length) lines.push(row);
      var top = pad + 32, Ht = top + Math.ceil(r.height) + (lines.length ? 14 + lines.length * 22 : 0) + pad;
      cv.width = Wd * s; cv.height = Ht * s; x.scale(s, s);
      x.fillStyle = bg; x.fillRect(0, 0, Wd, Ht);
      x.fillStyle = fg(); x.font = '600 16px Segoe UI, sans-serif'; x.fillText(name(bk), pad, pad + 16);
      var img = new Image();
      img.onload = function(){
        x.drawImage(img, pad, top, r.width, r.height);
        x.font = '13px Segoe UI, sans-serif';
        lines.forEach(function(rw, li){ var y = top + r.height + 14 + li * 22;
          rw.forEach(function(it){ x.fillStyle = it.L.c; x.fillRect(pad + it.x, y + 2, 12, 12); x.fillStyle = fg(); x.fillText(it.L.t, pad + it.x + 18, y + 12); }); });
        canvasOut(cv, bk);
      };
      img.onerror = function(){ toast('Image impossible.'); };
      img.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(new XMLSerializer().serializeToString(k));
    }
    function pngRows(bk){
      var rows = $$('.bk-b .row', bk).map(function(rw){ return { k: (rw.firstElementChild || rw).textContent.trim(), n: +(($('.num', rw) || {}).textContent || 0) }; });
      if (!rows.length) return;
      var pad = 20, s = 2, Wd = 820, lw = 380, rh = 28, top = pad + 36, Ht = top + rows.length * rh + pad, max = Math.max.apply(null, rows.map(function(r){ return r.n; })) || 1;
      var cv = el('canvas'), x = cv.getContext('2d'), acc = getComputedStyle($('.bar', bk) || bk).backgroundColor;
      cv.width = Wd * s; cv.height = Ht * s; x.scale(s, s);
      x.fillStyle = getComputedStyle(bk).backgroundColor; x.fillRect(0, 0, Wd, Ht);
      x.fillStyle = fg(); x.font = '600 16px Segoe UI, sans-serif'; x.fillText(name(bk), pad, pad + 16);
      x.font = '13px Segoe UI, sans-serif';
      rows.forEach(function(r, i){
        var y = top + i * rh, t = r.k;
        while (t.length > 3 && x.measureText(t).width > lw - 10) t = t.slice(0, -2);
        if (t !== r.k) t = t.replace(/.$/, '…');
        x.fillStyle = fg(); x.fillText(t, pad, y + 15);
        x.fillStyle = acc; x.fillRect(pad + lw, y + 6, Math.max(3, (Wd - 2 * pad - lw - 50) * r.n / max), 10);
        x.fillStyle = fg(); x.textAlign = 'right'; x.fillText(String(r.n), Wd - pad, y + 15); x.textAlign = 'left';
      });
      canvasOut(cv, bk);
    }

    // --- CSV d'un encart (« ; » + BOM : ouverture directe dans Excel FR) ---
    function cell(v){
      v = String(v === null || v === undefined ? '' : v).replace(/\s+/g, ' ').trim();
      if (/^[=+\-@]/.test(v)) v = '\'' + v;     // pas de formule exécutée à l'ouverture
      return /[";]/.test(v) ? '"' + v.replace(/"/g, '""') + '"' : v;
    }
    function csv(bk){
      var rows = [], tb = $('.bk-b table', bk);
      if (tb) $$('tr', tb).forEach(function(tr, i){
        var r = $$('th,td', tr).map(function(c){ return c.textContent; }), a = $('a[href]', tr);
        r.push(i === 0 ? 'Lien' : (a ? a.href : '')); rows.push(r); });
      else if ($('.bk-b .row', bk)) { rows.push(['Libellé', 'Valeur', 'Lien']);
        $$('.bk-b .row', bk).forEach(function(rw){ var a = $('a[href]', rw); rows.push([(rw.firstElementChild || rw).textContent, ($('.num', rw) || {}).textContent, a ? a.href : '']); }); }
      else { rows.push(['Indicateur', 'Valeur', 'Détail']);
        $$('.bk-b .kpi', bk).filter(function(k){ return !k.hidden; }).forEach(function(k){ rows.push([($('span', k) || {}).textContent, ($('b', k) || {}).textContent, ($('small', k) || {}).textContent]); }); }
      save(new Blob(['﻿' + rows.map(function(r){ return r.map(cell).join(';'); }).join('\r\n')], { type: 'text/csv;charset=utf-8' }), name(bk) + '.csv');
    }

    // --- barre d'outils ---
    var tb = $('#tb'); tb.innerHTML = '';
    bEdit = btn('', 'Déplacer (poignée ⠿), redimensionner, retirer ou ajouter des encarts ; cliquer un titre pour le renommer', function(){ setEdit(!editing()); }, 'pri');
    var wrap = el('span', 'addwrap ed'); bAdd = btn('+ Ajouter ▾', 'Réafficher un encart retiré ou ajouter une note', openMenu); wrap.appendChild(bAdd);
    bTheme = btn('', 'Thème de la page (Auto suit Windows)', function(){
      var h = D.documentElement, c = TH[(TH.indexOf(h.getAttribute('data-theme') || '') + 1) % TH.length];
      if (c) h.setAttribute('data-theme', c); else h.removeAttribute('data-theme'); themeLabel(); touch(); });
    [bEdit, wrap,
     btn('💾 Enregistrer la page', 'Télécharger cette page avec sa mise en page (nouveau fichier .html)', savePage),
     btn('▶ Présenter', 'Un encart par écran, en plein écran', present),
     btn('🖨 Imprimer / PDF', 'Imprimer ou enregistrer en PDF (choisir « Microsoft Print to PDF »)', function(){ setEdit(false); window.print(); }),
     btn('⬇ Données (JSON)', 'Toutes les données du tableau de bord (import Power BI : Obtenir des données > JSON)', function(){
       save(new Blob([JSON.stringify(data, null, 2)], { type: 'application/json' }), fileBase() + ' (données).json'); }),
     bTheme].forEach(function(b){ tb.appendChild(b); });
    $$('.bk').forEach(tools);
    $$('[contenteditable]').forEach(function(e){ e.removeAttribute('contenteditable'); });
    D.body.classList.remove('editing'); setEdit(false); themeLabel();
  }

  run();
  return 'ok';
})(__P__)
'@

# --- Export Excel (COM : Excel déjà installé sur le poste, aucun .exe livré) ---------
# Synthèse (indicateurs + graphiques natifs) puis une feuille par indicateur ; titres de
# fiches = liens cliquables vers Confluence.
function New-BtDashboardWorkbook {
    param($Data, [string]$Path, [string]$Version = '')
    $xl = $null; $wb = $null
    $sheets = @('Synthèse', 'Par jour', 'Sans réponse', 'Pages commentées', 'Consignes phares', 'Nouvelles consignes',
        'Fiches à revoir', 'Rubriques', 'Jours-heures', 'J''aime', 'Contributeurs', 'Vues par personne')
    try {
        $xl = New-Object -ComObject Excel.Application
        $xl.Visible = $false; $xl.DisplayAlerts = $false; $xl.ScreenUpdating = $false
        $wb = $xl.Workbooks.Add()
        while ($wb.Worksheets.Count -lt $sheets.Count) { [void]$wb.Worksheets.Add([Type]::Missing, $wb.Worksheets.Item($wb.Worksheets.Count)) }
        for ($i = 1; $i -le $sheets.Count; $i++) { $wb.Worksheets.Item($i).Name = $sheets[$i - 1] }
        $S = @{}; for ($i = 1; $i -le $sheets.Count; $i++) { $S[$sheets[$i - 1]] = $wb.Worksheets.Item($i) }
        $newList = { New-Object 'System.Collections.Generic.List[object[]]' }   # (≠ $l : PowerShell ignore la casse)
        # Écriture par blocs (object[,] -> Range.Value2) : l'affectation cellule par cellule
        # de nombres via COM échoue sous PowerShell (« cast Double -> String »).
        # Données Confluence = texte NON FIABLE : un titre « =WEBSERVICE(…) » ou « =HYPERLINK(…) »
        # deviendrait une formule exécutée par Excel (injection de formules). Toute chaîne
        # commençant par = + - @ (ou tabulation / retour) est donc préfixée d'une apostrophe
        # (texte). Seules les formules de l'appli elle-même passent, via [BtFormula].
        $put = {
            param($ws, [int]$r, [int]$c, [System.Collections.Generic.List[object[]]]$rows)
            if (-not $rows.Count) { return }
            $n = $rows.Count; $m = $rows[0].Length
            $a = New-Object 'object[,]' $n, $m
            for ($i = 0; $i -lt $n; $i++) { for ($j = 0; $j -lt $m; $j++) {
                $v = $rows[$i][$j]
                if ($v -is [hashtable] -and $v.ContainsKey('BtFormula')) { $v = [string]$v.BtFormula }
                elseif ($v -is [string] -and $v -match '^[=+\-@\t\r\n]') { $v = "'" + $v }
                $a[$i, $j] = $v } }
            $ws.Range($ws.Cells.Item($r, $c), $ws.Cells.Item($r + $n - 1, $c + $m - 1)).Value2 = $a
        }
        $one = { param($ws, [int]$r, [int]$c, $v) $l = & $newList; $l.Add([object[]]@($v)); & $put $ws $r $c $l }
        $head = {
            param($ws, [string[]]$cols, [int[]]$widths)
            $l = & $newList; $l.Add([object[]]$cols); & $put $ws 1 1 $l
            $h = $ws.Range($ws.Cells.Item(1, 1), $ws.Cells.Item(1, $cols.Count))
            $h.Font.Bold = $true; $h.Font.Color = 0xFFFFFF; $h.Interior.Color = 0xCE8800   # BGR : bleu #0088CE
            for ($c = 0; $c -lt $widths.Count; $c++) { $ws.Columns.Item($c + 1).ColumnWidth = $widths[$c] }
        }
        # Via COM depuis PowerShell, Excel lit NumberFormat dans la langue de l'utilisateur
        # (« jj/mm/aaaa » en français, « dd/mm/yyyy » en anglais) : on essaie les deux.
        $dateFmt = { param($rng) foreach ($f in @('jj/mm/aaaa', 'dd/mm/yyyy', 'tt.mm.jjjj')) { try { $rng.NumberFormat = $f; break } catch { } } }
        $oa = {
            param([string]$s)
            if (-not $s) { return '' }
            foreach ($f in @('yyyy-MM-dd', 'dd/MM/yyyy')) { try { return [datetime]::ParseExact($s.Substring(0, 10), $f, [Globalization.CultureInfo]::InvariantCulture).ToOADate() } catch { } }
            return $s
        }
        $link = { param($ws, [int]$r, [int]$c, [string]$url, [string]$t) if ($url) { try { [void]$ws.Hyperlinks.Add($ws.Cells.Item($r, $c), $url, '', $url, $t) } catch { } } }
        $num = { param($v) if ($null -eq $v -or "$v" -eq '') { '' } else { [double]$v } }

        # --- Par jour.
        $ws = $S['Par jour']
        & $head $ws @('Date', 'Commentaires', 'Réponses', 'Total commentaires', 'Fiches créées', 'Fiches mises à jour') @(14, 15, 12, 19, 15, 20)
        $l = & $newList; $r = 2
        foreach ($d in @($Data.days)) { $l.Add([object[]]@((& $oa ([string]$d.d)), [double]$d.c, [double]$d.r, @{ BtFormula = "=B$r+C$r" }, (& $num $d.cr), (& $num $d.up))); $r++ }
        & $put $ws 2 1 $l; $lastDay = $r - 1
        if ($lastDay -ge 2) { & $dateFmt $ws.Range("A2:A$lastDay") }

        # --- Sans réponse.
        $ws = $S['Sans réponse']
        & $head $ws @('Fiche', 'Auteur', 'Posté le', 'En attente (jours)') @(70, 26, 14, 18)
        $ws.Columns.Item(1).NumberFormat = '@'
        $l = & $newList; foreach ($u in @($Data.unanswered)) { $l.Add([object[]]@([string]$u.k, [string]$u.by, (& $oa ([string]$u.date)), [double]$u.age)) }
        & $put $ws 2 1 $l
        $r = 2; foreach ($u in @($Data.unanswered)) { & $link $ws $r 1 ([string]$u.url) ([string]$u.k); $r++ }
        $nUn = $r - 1
        if ($nUn -ge 2) { & $dateFmt $ws.Range("C2:C$nUn") }
        if ($Data.expertNote) { & $one $ws ($nUn + 2) 1 ([string]$Data.expertNote) }

        # --- Pages commentées.
        $ws = $S['Pages commentées']
        & $head $ws @('Fiche', 'Commentaires', 'J''aime', 'Rubrique', 'Dernière mise à jour') @(70, 15, 10, 30, 20)
        $ws.Columns.Item(1).NumberFormat = '@'
        $l = & $newList; foreach ($p in @($Data.topPages)) { $l.Add([object[]]@([string]$p.k, [double]$p.n, (& $num $p.likes), [string]$p.rub, (& $oa ([string]$p.lu)))) }
        & $put $ws 2 1 $l
        $r = 2; foreach ($p in @($Data.topPages)) { & $link $ws $r 1 ([string]$p.url) ([string]$p.k); $r++ }
        $nP = $r - 1
        if ($nP -ge 2) { & $dateFmt $ws.Range("E2:E$nP") }

        # --- Listes simples {k, n, url}.
        $simple = {
            param($ws, $rows, [string]$label, [string]$numLabel)
            & $head $ws @($label, $numLabel) @(70, 16)
            $ws.Columns.Item(1).NumberFormat = '@'          # texte (un titre « =… » n'est pas une formule)
            $l = & $newList; foreach ($x in @($rows)) { $l.Add([object[]]@([string]$x.k, [double]$x.n)) }
            & $put $ws 2 1 $l
            $r = 2; foreach ($x in @($rows)) { & $link $ws $r 1 ([string]$x.url) ([string]$x.k); $r++ }
            return ($r - 1)
        }
        $isViews = ([string]$Data.viewsSource) -like 'Consultations*'
        $nV = & $simple $S['Consignes phares'] $Data.views 'Consigne / fiche' $(if ($isViews) { 'Consultations' } else { 'Commentaires' })
        & $one $S['Consignes phares'] ($nV + 2) 1 "Source : $($Data.viewsSource)"
        $nL = & $simple $S['J''aime'] $Data.likes 'Fiche' 'J''aime'
        $nU = & $simple $S['Contributeurs'] $Data.topUsers 'Contributeur' 'Commentaires'
        $nR = & $simple $S['Rubriques'] $Data.rubriques 'Rubrique' 'Commentaires'

        # --- Consultations par personne (si elles ont été chargées dans le tableau de bord).
        $ws = $S['Vues par personne']
        & $head $ws @('Personne', 'Vues', 'Fiches différentes consultées') @(40, 12, 30)
        $ws.Columns.Item(1).NumberFormat = '@'
        $l = & $newList; foreach ($p in @($Data.people | Where-Object { $_ })) { $l.Add([object[]]@([string]$p.k, [double]$p.n, [double]$p.p)) }
        if ($l.Count) { & $put $ws 2 1 $l } else { & $one $ws 2 1 'Non chargées ou indisponibles au moment de l''export' }

        # --- Nouvelles consignes.
        $ws = $S['Nouvelles consignes']
        & $head $ws @('Fiche', 'Rubrique', 'Auteur', 'Créée le') @(70, 30, 26, 14)
        $ws.Columns.Item(1).NumberFormat = '@'
        $l = & $newList; foreach ($p in @($Data.newPages)) { $l.Add([object[]]@([string]$p.k, [string]$p.rub, [string]$p.by, (& $oa ([string]$p.date)))) }
        & $put $ws 2 1 $l
        $r = 2; foreach ($p in @($Data.newPages)) { & $link $ws $r 1 ([string]$p.url) ([string]$p.k); $r++ }
        if ($r - 1 -ge 2) { & $dateFmt $ws.Range("D2:D$($r - 1)") }

        # --- Fiches à revoir.
        $ws = $S['Fiches à revoir']
        & $head $ws @('Fiche', 'Dernière mise à jour', 'Commentaires sur la période') @(70, 20, 26)
        $ws.Columns.Item(1).NumberFormat = '@'
        $l = & $newList; foreach ($p in @($Data.stale)) { $l.Add([object[]]@([string]$p.k, (& $oa ([string]$p.lu)), [double]$p.n)) }
        & $put $ws 2 1 $l
        $r = 2; foreach ($p in @($Data.stale)) { & $link $ws $r 1 ([string]$p.url) ([string]$p.k); $r++ }
        if ($r - 1 -ge 2) { & $dateFmt $ws.Range("B2:B$($r - 1)") }

        # --- Jours × heures (échelle de couleurs).
        $ws = $S['Jours-heures']
        $hdr = [object[]](@('') + (0..23 | ForEach-Object { "$($_)h" }))
        $l = & $newList; $l.Add($hdr)
        $dow = @('Lundi', 'Mardi', 'Mercredi', 'Jeudi', 'Vendredi', 'Samedi', 'Dimanche')
        $hm = @($Data.heat)
        for ($d = 0; $d -lt 7; $d++) { $row = @($dow[$d]); for ($h = 0; $h -lt 24; $h++) { $row += [double]$(if ($hm.Count -gt $d) { @($hm[$d])[$h] } else { 0 }) }; $l.Add([object[]]$row) }
        & $put $ws 1 1 $l
        $ws.Range('A1:Y1').Font.Bold = $true; $ws.Range('A1:A8').Font.Bold = $true
        $ws.Columns.Item(1).ColumnWidth = 12
        try { [void]$ws.Range('B2:Y8').FormatConditions.AddColorScale(2) } catch { }

        # --- Synthèse : indicateurs + graphiques natifs.
        $ws = $S['Synthèse']
        $k = $Data.k
        & $one $ws 1 1 'Tableau de bord Biblio-Tech · TAM'
        $ws.Cells.Item(1, 1).Font.Size = 18; $ws.Cells.Item(1, 1).Font.Bold = $true
        & $one $ws 2 1 ("Période du $($Data.from) au $($Data.to)  ·  extrait le $(Get-Date -Format 'dd/MM/yyyy HH:mm')" + $(if ($Version) { "  ·  Biblio-Tech $Version" } else { '' }))
        $ws.Cells.Item(2, 1).Font.Color = 0x808080
        $hrs = { param($v) if ($null -eq $v -or "$v" -eq '') { '–' } elseif ([double]$v -lt 48) { '{0:N0} h' -f [double]$v } else { '{0:N1} j' -f ([double]$v / 24) } }
        $pct = { param($cur, $prev) if ($null -eq $prev -or "$prev" -eq '' -or [double]$prev -eq 0) { '' } else { '{0:+0;-0} % vs période préc.' -f (100 * ([double]$cur - [double]$prev) / [double]$prev) } }
        $kp = & $newList
        $kp.Add([object[]]@('Commentaires postés', 'dont réponses', 'Sans réponse', 'Délai médian 1re réponse', 'Répondu < 48 h'))
        $kp.Add([object[]]@([double]$k.comments, [double]$k.replies, (& $num $k.unanswered), (& $hrs $k.medianH), $(if ($null -ne $k.pct48) { "$($k.pct48) %" } else { '–' })))
        $kp.Add([object[]]@((& $pct $k.comments $k.prevComments), '', $(if ($k.questions) { "sur $($k.questions) question(s)" } else { '' }), '', ''))
        $kp.Add([object[]]@('', '', '', '', ''))
        $kp.Add([object[]]@('Pages commentées', 'Contributeurs', 'Nouvelles fiches', 'Fiches mises à jour', 'Fiches > 12 mois sans MAJ'))
        $kp.Add([object[]]@([double]$k.pagesCommented, [double]$k.users, (& $num $k.created), (& $num $k.updated), (& $num $k.stale12)))
        $kp.Add([object[]]@('', '', (& $pct $k.created $k.prevCreated), (& $pct $k.updated $k.prevUpdated), 'sur l''ensemble du périmètre'))
        & $put $ws 4 1 $kp
        foreach ($rr in @(4, 8)) { $ws.Range("A$($rr):E$($rr)").Font.Color = 0x808080 }
        foreach ($rr in @(5, 9)) { $g = $ws.Range("A$($rr):E$($rr)"); $g.Font.Size = 20; $g.Font.Bold = $true; $g.HorizontalAlignment = -4131 }
        foreach ($rr in @(6, 10)) { $ws.Range("A$($rr):E$($rr)").Font.Color = 0x808080; $ws.Range("A$($rr):E$($rr)").Font.Italic = $true }
        foreach ($c in 1..10) { $ws.Columns.Item($c).ColumnWidth = 24 }
        if ($Data.truncated) { & $one $ws 11 1 '(limite de chargement atteinte : chiffres partiels)' }
        & $one $ws 3 1 ('Périmètre : ' + (@($Data.scope) -join ' · '))
        $ws.Cells.Item(3, 1).Font.Color = 0x808080
        & $one $ws 12 1 'Ouvrir Biblio-Tech (Confluence)'
        & $link $ws 12 1 ([string]$Data.base) 'Ouvrir Biblio-Tech (Confluence)'

        $top = $ws.Rows.Item(14).Top
        $chart = {
            param([int]$type, $src, [string]$title, [double]$x, [double]$y, [double]$w, [double]$h, [bool]$legend, [bool]$reverse)
            $co = $ws.ChartObjects().Add($x, $y, $w, $h); $ch = $co.Chart
            $ch.ChartType = $type; $ch.SetSourceData($src)
            $ch.HasTitle = $true; $ch.ChartTitle.Text = $title; $ch.HasLegend = $legend
            if ($reverse) { try { $ch.Axes(1).ReversePlotOrder = $true } catch { } }
            return $ch
        }
        if ($lastDay -ge 2) {
            $ch = & $chart 52 $S['Par jour'].Range("A1:C$lastDay") 'Commentaires par jour' 5 $top 900 260 $true $false   # xlColumnStacked
            try { $ch.SeriesCollection(1).Format.Fill.ForeColor.RGB = 0xCE8800; $ch.SeriesCollection(2).Format.Fill.ForeColor.RGB = 0x0B9EF5 } catch { }
            $top += 270
            # Colonnes non contiguës (dates + E:F) : séparateur de plages dépendant de la langue et
            # Union inaccessible via COM -> source E:F puis axe des dates posé sur chaque série.
            $ch = & $chart 51 $S['Par jour'].Range("E1:F$lastDay") 'Activité éditoriale (fiches créées / mises à jour)' 5 $top 900 240 $true $false   # xlColumnClustered
            foreach ($si in 1, 2) { try { $ch.SeriesCollection($si).XValues = $S['Par jour'].Range("A2:A$lastDay") } catch { } }
            try { $ch.SeriesCollection(1).Format.Fill.ForeColor.RGB = 0x5EC522; $ch.SeriesCollection(2).Format.Fill.ForeColor.RGB = 0xCE8800 } catch { }
            $top += 250
        }
        if ($nV -ge 2) { $ch = & $chart 57 $S['Consignes phares'].Range("A1:B$([Math]::Min($nV, 11))") 'Consignes phares' 5 $top 445 300 $false $true; try { $ch.SeriesCollection(1).Format.Fill.ForeColor.RGB = 0x0B9EF5 } catch { } }
        if ($nP -ge 2) { $ch = & $chart 57 $S['Pages commentées'].Range("A1:B$([Math]::Min($nP, 11))") 'Pages les plus commentées' 460 $top 445 300 $false $true; try { $ch.SeriesCollection(1).Format.Fill.ForeColor.RGB = 0xCE8800 } catch { } }
        $top += 310
        if ($nR -ge 2) { [void](& $chart -4120 $S['Rubriques'].Range("A1:B$nR") 'Commentaires par rubrique' 5 $top 445 300 $true $false) }   # xlDoughnut
        if ($nL -ge 2) { $ch = & $chart 57 $S['J''aime'].Range("A1:B$([Math]::Min($nL, 11))") 'Fiches les plus appréciées (J''aime)' 460 $top 445 300 $false $true; try { $ch.SeriesCollection(1).Format.Fill.ForeColor.RGB = 0x4444EF } catch { } }
        $ws.Activate()
        $wb.SaveAs($Path, 51)                                   # xlOpenXMLWorkbook (.xlsx)
    } finally {
        if ($wb) { try { $wb.Close($false) } catch { }; [void][Runtime.InteropServices.Marshal]::ReleaseComObject($wb) }
        if ($xl) { try { $xl.Quit() } catch { }; [void][Runtime.InteropServices.Marshal]::ReleaseComObject($xl) }
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()
    }
}

function Export-BtDashboardExcel {
    param($Ctx, [string]$Json)
    $say = { param($t) try { [void]$script:Ctx.Dash.WebView.CoreWebView2.ExecuteScriptAsync("document.getElementById('st').textContent = " + (ConvertTo-Json ([string]$t))) } catch { } }
    try {
        $data = $Json | ConvertFrom-Json
        # Dates au format strict (elles entrent dans le NOM du fichier : pas de « ..\ »).
        if ([string]$data.from -notmatch '^\d{4}-\d{2}-\d{2}$' -or [string]$data.to -notmatch '^\d{4}-\d{2}-\d{2}$') { throw 'période invalide' }
        $dir = $null
        try { $dir = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path } catch { }
        if (-not $dir -or -not (Test-Path $dir)) { $dir = [Environment]::GetFolderPath('MyDocuments') }
        $path = Join-Path $dir ("Biblio-Tech tableau de bord {0} au {1} ({2}).xlsx" -f $data.from, $data.to, (Get-Date -Format 'yyyy-MM-dd HH\hmm'))
        Write-BtLog "[DASH] Export Excel -> $path"
        New-BtDashboardWorkbook $data $path $Ctx.Config.Version
        & $say "Export Excel enregistré : $path"
        try { Start-Process -FilePath $path } catch { }
    } catch {
        Write-BtLog "[DASH] Export Excel KO : $($_.Exception.Message)"
        & $say "Export Excel impossible (Excel installé ?) : $($_.Exception.Message)"
    }
}

# Page HTML autonome construite par le tableau de bord (« de|à|<html> ») -> Téléchargements.
function Export-BtDashboardHtml {
    param($Ctx, [string]$Msg)
    $say = { param($t) try { [void]$script:Ctx.Dash.WebView.CoreWebView2.ExecuteScriptAsync("document.getElementById('st').textContent = " + (ConvertTo-Json ([string]$t))) } catch { } }
    try {
        # Dates au format strict (elles entrent dans le NOM du fichier : pas de « ..\ »).
        if ($Msg -notmatch '^(\d{4}-\d{2}-\d{2})\|(\d{4}-\d{2}-\d{2})\|') { throw 'période invalide' }
        $from = $Matches[1]; $to = $Matches[2]; $html = $Msg.Substring(22)
        if (-not $html.StartsWith('<!doctype html>') -or $html.Length -gt 40MB) { throw 'contenu inattendu' }
        $dir = $null
        try { $dir = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path } catch { }
        if (-not $dir -or -not (Test-Path $dir)) { $dir = [Environment]::GetFolderPath('MyDocuments') }
        $path = Join-Path $dir ("Biblio-Tech tableau de bord {0} au {1} ({2}).html" -f $from, $to, (Get-Date -Format 'yyyy-MM-dd HH\hmm'))
        [IO.File]::WriteAllText($path, $html, (New-Object System.Text.UTF8Encoding($false)))
        Write-BtLog "[DASH] Export HTML -> $path ($([Math]::Round($html.Length / 1KB)) Ko)"
        & $say "Page HTML enregistrée : $path"
        try { Start-Process -FilePath $path } catch { }
    } catch {
        Write-BtLog "[DASH] Export HTML KO : $($_.Exception.Message)"
        & $say "Export HTML impossible : $($_.Exception.Message)"
    }
}

# Clic sur un lien du tableau de bord : lecteur intégré (Confluence uniquement, sinon
# navigateur via Open-BtReader) ou navigateur si Ctrl / Maj. L'élément épinglable est la
# PAGE (sans focusedCommentId) ; le lecteur, lui, s'ouvre sur le commentaire.
function Open-BtDashboardLink {
    param($Ctx, [string]$Json)
    $o = $null; try { $o = $Json | ConvertFrom-Json } catch { }
    $u = if ($o) { [string]$o.u } else { '' }
    if (-not (Test-BtHttpUrl $u)) { return }
    if ($o.ext) { Open-BtExternal $u; return }
    $page = ($u -replace '#.*$', '') -replace '([?&])focusedCommentId=\d+&?', '$1' -replace '[?&]$', ''
    $t = ([string]$o.t -replace '[\r\n\x00-\x1F]', ' ').Trim()
    Open-BtReader $Ctx ([pscustomobject]@{ url = $page; title = $t.Substring(0, [Math]::Min(300, $t.Length)) }) -Url $u
}

# Titre réduit à ses mots (sans casse, accents, émojis, ponctuation ni pluriel) : deux titres se
# comparent EN ENTIER, une autre section contenant seulement « TAM » ne correspond pas.
function ConvertTo-BtTitleKey {
    param([string]$Title)
    try { $Title = $Title.Normalize([System.Text.NormalizationForm]::FormD) } catch { }
    return ((($Title -replace '\p{Mn}', '') -replace '[^\p{L}\p{Nd}]+', ' ').Trim().ToLowerInvariant() -replace 's(?= |$)', '')
}

# Périmètre du tableau de bord : @{ Pages = @(@{ id; t; u; find }); Missing = @(titres) }.
#   1) pages liées dans la section de l'accueil intitulée DashScopeTitle (ou DashScopePages) ;
#   2) rubriques de l'accueil nommées dans DashScopeRubrics ; absente des rubriques lues ->
#      find = $true, la page injectée la cherche par son titre sous l'accueil.
# Section introuvable -> Missing : le tableau de bord le signale, il ne montre JAMAIS tout le site.
function Get-BtDashScope {
    param($Ctx)
    $cfg = $Ctx.Config
    $seen = @{}; $out = @(); $missing = @()
    $fixed = @($cfg.DashScopePages | Where-Object { [string]$_ -match '^\d{1,19}$' })
    if ($fixed.Count) {
        foreach ($f in $fixed) { if (-not $seen[[string]$f]) { $seen[[string]$f] = $true; $out += @{ id = [string]$f; t = ''; u = ''; find = $false } } }
    } elseif ($cfg.DashScopeTitle) {
        $want = ConvertTo-BtTitleKey $cfg.DashScopeTitle
        $site = ([uri][string]$cfg.BaseUrl).Host
        foreach ($s in @($Ctx.Home.Sections | Where-Object { $_ -and (ConvertTo-BtTitleKey $_.title) -eq $want })) {
            foreach ($l in @($s.links | Where-Object { $_ -and -not $_.ext })) {
                $u = $null; try { $u = [uri][string]$l.u } catch { }
                if (-not $u -or -not $u.IsAbsoluteUri -or $u.Host -ne $site) { continue }
                $id = [string]$l.id
                if ($id -eq [string]$cfg.HomePageId) { continue }           # l'accueil couvrirait tout le site
                $key = if ($id) { $id } else { $u.AbsolutePath }
                if ($seen[$key]) { continue }
                $seen[$key] = $true
                $out += @{ id = $id; t = [string]$l.t; u = $u.AbsoluteUri; find = $false }
            }
        }
        if (-not $out.Count) { $missing += [string]$cfg.DashScopeTitle }
    }
    foreach ($name in @($cfg.DashScopeRubrics | Where-Object { $_ })) {
        $want = ConvertTo-BtTitleKey $name
        $r = @($Ctx.Home.Rubrics | Where-Object { $_ -and [string]$_.id -match '^\d{1,19}$' -and (ConvertTo-BtTitleKey $_.title) -eq $want })[0]
        if (-not $r) { $out += @{ id = ''; t = [string]$name; u = ''; find = $true }; continue }
        if ($seen[[string]$r.id]) { continue }
        $seen[[string]$r.id] = $true
        $out += @{ id = [string]$r.id; t = [string]$r.title; u = ''; find = $false }
    }
    return @{ Pages = $out; Missing = $missing }
}

# Page Confluence légère (JSON) servant d'origine à la page injectée.
function Get-BtDashUrl {
    param($Ctx)
    return ($Ctx.Config.BaseUrl.TrimEnd('/') + '/rest/api/user/current')
}

# (Re)crée le WebView du tableau de bord dans sa fenêtre et charge la page.
function New-BtDashWebView {
    param($Ctx)
    $d = $Ctx.Dash
    $box = $d.Window.FindName('Host')
    $box.Children.Clear()
    if ($d.WebView) { try { $d.WebView.Dispose() } catch { } }
    $wv = New-BtWebView $Ctx
    [void]$box.Children.Add($wv)
    $d.WebView = $wv
    $wv.add_CoreWebView2InitializationCompleted({ param($s, $e)
        if (-not $e.IsSuccess) { Write-BtLog "[DASH] Init WebView2 KO : $($e.InitializationException.Message)"; return }
        $cw = $s.CoreWebView2
        Set-BtWebTheme $script:Ctx $s           # la page suit le thème Windows (prefers-color-scheme)
        Set-BtWebHardening $script:Ctx $cw -WebMessages   # messages web : seul ce WebView en reçoit
        # Liens des listes -> navigateur par défaut.
        $cw.add_NewWindowRequested({ param($a, $b) $b.Handled = $true; Open-BtExternal ([string]$b.Uri) })
        # Navigation du tableau de bord : Confluence uniquement (aucun autre site ne peut s'y
        # charger, donc aucun autre site ne peut lui poster de message).
        $cw.add_NavigationStarting({ param($a, $b)
            $u = $null; try { $u = [uri]$b.Uri } catch { }
            if ($u -and ($u.Scheme -eq 'about' -or $u.Scheme -eq 'data')) { return }
            if (-not $u -or $u.Host -ne $script:Ctx.ConfHost) { $b.Cancel = $true; Write-BtLog "[SECU] Tableau de bord : navigation bloquée ($([string]$b.Uri))." } })
        # Diagnostics remontés par la page -> journal de l'appli ; demande d'export Excel.
        # Seuls les messages de la page Confluence sont pris en compte.
        $cw.add_WebMessageReceived({ param($a, $b)
            $src = ''; try { $src = ([uri]$b.Source).Host } catch { }
            if ($src -ne $script:Ctx.ConfHost) { Write-BtLog "[SECU] Message web ignoré (origine $src)."; return }
            $m = ''; try { $m = [string]$b.TryGetWebMessageAsString() } catch { }
            if ($m.StartsWith('EXPORT:')) { Export-BtDashboardExcel $script:Ctx $m.Substring(7) }
            elseif ($m.StartsWith('EXPORTHTML:')) { Export-BtDashboardHtml $script:Ctx $m.Substring(11) }
            elseif ($m.StartsWith('OPEN:')) { Open-BtDashboardLink $script:Ctx $m.Substring(5) }
            elseif ($m) {
                # Une ligne de journal, bornée : pas d'injection de fausses lignes.
                $m = ($m -replace '[\r\n\x00-\x1F]', ' ')
                Write-BtLog $m.Substring(0, [Math]::Min(500, $m.Length))
            } })
    })
    $wv.add_NavigationCompleted({ param($s, $e)
        $c = $script:Ctx
        $u = $null; try { $u = $s.Source } catch { }
        if (-not $u -or $u.Scheme -eq 'about' -or $u.Scheme -eq 'data') { return }
        if ($u.Host -ne $c.ConfHost -or $u.AbsolutePath -match '(?i)/(login|dologin|authenticate)\.action') {
            Write-BtLog '[DASH] Session non valide : tableau de bord non chargé.'
            try { $s.NavigateToString('<body style="background:#0F172A;color:#E2E8F0;font:14px Segoe UI;padding:40px">Connexion à Confluence requise : connectez-vous depuis la fenêtre principale de Biblio-Tech puis rouvrez le tableau de bord.</body>') } catch { }
            return
        }
        $sc = Get-BtDashScope $c
        $p = @{ base = $c.Config.BaseUrl.TrimEnd('/'); space = [string]$c.Config.SpaceKey; max = [int]$c.Config.DashMaxComments; viewMax = [int]$c.Config.DashViewPages; homeId = [string]$c.Config.HomePageId; experts = @($c.Config.DashExpertGroups | Where-Object { $_ }); scope = @($sc.Pages); miss = @($sc.Missing); ver = [string]$c.Config.Version } | ConvertTo-Json -Compress -Depth 4
        try { [void]$s.CoreWebView2.ExecuteScriptAsync($script:BtDashJs.Replace('__P__', $p)) } catch { Write-BtLog "[DASH] Injection KO : $($_.Exception.Message)" }
    })
    $wv.Source = [uri](Get-BtDashUrl $Ctx)
}

function Show-BtDashboard {
    param($Ctx)
    if ($Ctx.Demo) { Show-BtFlash $Ctx 'Tableau de bord indisponible en mode démonstration.'; return }
    if (-not $script:BtWebView2Ok) { Show-BtFlash $Ctx 'WebView2 absent : tableau de bord indisponible.'; return }
    if (-not $Ctx.Ready) { Show-BtFlash $Ctx 'Connexion à Confluence requise pour le tableau de bord.'; return }
    # Le périmètre vient de l'accueil : s'il est en cours de lecture, ouverture juste après.
    $sc = Get-BtDashScope $Ctx
    if (($sc.Missing.Count -or @($sc.Pages | Where-Object { $_.find }).Count) -and (-not $Ctx.Home.At -or $Ctx.Home.Probe.Phase -ne '')) {
        $Ctx.Dash.Want = $true
        Show-BtFlash $Ctx 'Lecture du périmètre : le tableau de bord s''ouvre dans un instant…'
        return
    }
    $Ctx.Dash.Want = $false
    $d = $Ctx.Dash
    if (-not $d.Window) {
        $win = [System.Windows.Markup.XamlReader]::Parse($script:BtDashXaml)
        Set-BtThemeResources $win
        Set-BtTitleBarTheme $win          # barre de titre Windows au thème
        $ico = New-BtImageSource (Get-BtAppIconPath 'png') 64
        if ($ico) { $win.Icon = $ico }
        Register-BtWindowIcon $win
        $d.Window = $win
        $win.Add_Closing({ param($s, $e) if (-not $script:Ctx.Quitting) { $e.Cancel = $true; $s.Hide() } })
        New-BtDashWebView $Ctx
        Write-BtLog '[DASH] Tableau de bord ouvert.'
    } elseif (-not $d.Window.IsVisible) {
        # Réouverture : on repart de l'adresse d'origine (données fraîches). Un simple Reload()
        # rechargeait aussi la page « Connexion requise », même une fois reconnecté.
        $dead = -not $d.WebView.CoreWebView2      # navigateur intégré arrêté entre-temps
        if ($dead) { New-BtDashWebView $Ctx }
        else { try { Set-BtWebUrl $d.WebView (Get-BtDashUrl $Ctx) } catch { Write-BtLog "[DASH] Rechargement KO : $($_.Exception.Message)" } }
    }
    $d.Window.Show()
    if ($d.Window.WindowState -eq [System.Windows.WindowState]::Minimized) { $d.Window.WindowState = [System.Windows.WindowState]::Normal }
    $d.Window.Activate() | Out-Null
}
