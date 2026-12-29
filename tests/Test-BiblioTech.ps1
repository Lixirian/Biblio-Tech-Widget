# Tests hors ligne des fonctions pures de Biblio-Tech Widget. Aucune fenêtre, aucun
# réseau, aucun COM. Lancé par build-release.ps1 avant chaque publication (bloquant).
#   powershell -ExecutionPolicy Bypass -File tests\Test-BiblioTech.ps1
$ErrorActionPreference = 'Stop'
$app = Join-Path $PSScriptRoot '..\BiblioTech-Widget-PS'
foreach ($f in 'BtCommon', 'BtState', 'BtNet', 'BtSearch', 'BtAssist', 'BtReader', 'BtUpdate') { . (Join-Path $app "lib\$f.ps1") }
. (Join-Path $app 'config.ps1')
$script:fail = 0; $script:count = 0
function Assert($cond, $label) {
    $script:count++
    if ($cond) { Write-Host "PASS $label" }
    else { Write-Host "FAIL $label" -ForegroundColor Red; $script:fail++ }
}
function New-TestCtx([string]$Sort = 'relevance', [string]$Type = 'all') {
    @{ Config = $Config; ConfHost = ([uri]$Config.BaseUrl).Host
       State = @{ Scope = 'all'; Type = $Type; Sort = $Sort; IdpHost = 'idp.sncf.fr' } }
}

# --- Compare-BtVersion (aucune rétrogradation) ---
Assert ((Compare-BtVersion '1.1.26' '1.1.25') -eq 1)  'version : 1.1.26 > 1.1.25'
Assert ((Compare-BtVersion '1.1.25' '1.1.26') -eq -1) 'version : 1.1.25 < 1.1.26'
Assert ((Compare-BtVersion '1.1.26' '1.1.26') -eq 0)  'version : égalité'
Assert ((Compare-BtVersion '1.1.10' '1.1.9') -eq 1)   'version : comparaison numérique (10 > 9)'
Assert ((Compare-BtVersion '1.2' '1.1.99') -eq 1)     'version : longueurs différentes'
Assert ((Compare-BtVersion '1.1' '1.1.0') -eq 0)      'version : zéro final implicite'
Assert ((Compare-BtVersion 'v1.1.26' '1.1.26') -eq 0) 'version : préfixe non numérique ignoré'
Assert ($Config.Version -match '^\d+\.\d+\.\d+$')     'version : config.ps1 au format x.y.z'

# --- Test-BtHttpUrl (seules de vraies URL web sont ouvertes) ---
Assert (Test-BtHttpUrl 'https://confluence.apps.eul.sncf.fr/x?a=1') 'url : https accepté'
Assert (Test-BtHttpUrl 'http://exemple.fr/')                         'url : http accepté'
foreach ($bad in @('javascript:alert(1)', 'file:///C:/Windows/System32/calc.exe', 'ms-settings:privacy',
                   'C:\Windows\notepad.exe', '\\serveur\partage\x.exe', 'https://a b.fr', "https://a.fr/`n",
                   'https://a.fr/"x', 'https://a.fr/<x>', '/relative/path', '', ('https://a.fr/' + ('x' * 5000)))) {
    $lbl = if ($bad.Length -gt 40) { $bad.Substring(0, 40) + '…' } else { $bad }
    Assert (-not (Test-BtHttpUrl $bad)) "url : refusé « $($lbl -replace '[\r\n]', '\n') »"
}

# --- Get-BtReaderNavPolicy (lecteur limité à Confluence et à l'IdP) ---
$ctx = New-TestCtx
Assert ((Get-BtReaderNavPolicy $ctx 'https://confluence.apps.eul.sncf.fr/display/KM/x' $false) -eq 'stay')  'lecteur : Confluence reste'
Assert ((Get-BtReaderNavPolicy $ctx 'https://idp.sncf.fr/login' $false) -eq 'stay')                         'lecteur : IdP appris reste'
Assert ((Get-BtReaderNavPolicy $ctx 'about:blank' $false) -eq 'stay')                                       'lecteur : about:blank reste'
Assert ((Get-BtReaderNavPolicy $ctx 'https://autre.sncf.fr/sso' $true) -eq 'stay')                          'lecteur : redirection SSO https *.sncf.fr reste'
Assert ((Get-BtReaderNavPolicy $ctx 'https://autre.sncf.fr/page' $false) -eq 'external')                    'lecteur : clic vers *.sncf.fr -> navigateur'
Assert ((Get-BtReaderNavPolicy $ctx 'http://autre.sncf.fr/sso' $true) -eq 'external')                       'lecteur : redirection SSO en http refusée dans le lecteur'
Assert ((Get-BtReaderNavPolicy $ctx 'https://sncf.fr.pirate.com/login' $true) -eq 'external')               'lecteur : faux domaine sncf.fr.pirate.com -> navigateur'
Assert ((Get-BtReaderNavPolicy $ctx 'https://confluence.apps.eul.sncf.fr.pirate.com/' $false) -eq 'external') 'lecteur : hôte Confluence suffixé -> navigateur'
Assert ((Get-BtReaderNavPolicy $ctx 'https://www.google.com/' $false) -eq 'external')                       'lecteur : site externe -> navigateur'
Assert ((Get-BtReaderNavPolicy $ctx 'javascript:alert(1)' $false) -eq 'block')                              'lecteur : javascript: bloqué'
Assert ((Get-BtReaderNavPolicy $ctx 'file:///C:/x.html' $true) -eq 'block')                                 'lecteur : file: bloqué'
Assert ((Get-BtReaderNavPolicy $ctx 'ms-msdt:/id' $false) -eq 'block')                                      'lecteur : ms-* bloqué'
Assert ((Get-BtReaderNavPolicy $ctx 'data:text/html,<b>x</b>' $false) -eq 'block')                         'lecteur : data: bloqué'
Assert ((Get-BtReaderNavPolicy $ctx 'pas une url' $false) -eq 'block')                                      'lecteur : texte non URL bloqué'
$ctx.State.IdpHost = ''
Assert ((Get-BtReaderNavPolicy $ctx 'https://idp.sncf.fr/login' $false) -eq 'external')                     'lecteur : IdP non appris -> navigateur'
Assert (-not (Test-BtTrustedHost $ctx ''))                                                                   'lecteur : hôte vide non fiable'

# --- ConvertTo-BtCqlString (pas d'injection dans la requête CQL) ---
Assert ((ConvertTo-BtCqlString 'vpn') -eq 'vpn')                       'cql : texte simple inchangé'
Assert ((ConvertTo-BtCqlString 'a"b') -eq 'a\"b')                       'cql : guillemet échappé'
Assert ((ConvertTo-BtCqlString 'a\b') -eq 'a\\b')                       'cql : antislash échappé'
Assert ((ConvertTo-BtCqlString '\"') -eq '\\\"')                        'cql : antislash puis guillemet'
$inj = Format-BtKeywordClause (Resolve-BtQuery 'vpn" OR space = "PRIVE')
Assert ($inj -notmatch '(?<!\\)"\s*OR\s+space')                         'cql : tentative d''injection neutralisée'

# --- Resolve-BtQuery (langage courant, local) ---
$q = Resolve-BtQuery 'mon vpn se déconnecte sans arrêt depuis cette semaine, que faire ?'
Assert ($q.Natural)                                                     'langage : phrase reconnue comme langage courant'
Assert ($q.Intent -eq 'incident')                                       'langage : intention « incident »'
Assert ($q.Groups.Count -eq 2)                                          'langage : 2 notions (vpn, déconnecte)'
Assert ($q.Groups[0][0] -eq 'vpn')                                      'langage : notion vpn'
Assert (@($q.Groups[1]) -contains 'coupure')                            'langage : synonymes de déconnecte'
Assert (-not $q.Since)                                                  'langage : période ignorée hors « nouveautés »'
Assert ($q.Keywords -eq 'vpn déconnecte')                               'langage : mots-clés pour le scraping'

$q = Resolve-BtQuery 'nouvelles fiches cette semaine'
Assert ($q.Intent -eq 'news')                                           'langage : intention « nouveautés »'
Assert ($q.Since -eq '-7d')                                             'langage : période 7 jours retenue'
Assert ((Format-BtKeywordClause $q) -eq '')                             'langage : nouveautés sans sujet -> aucune clause'

$q = Resolve-BtQuery 'mot de passe'
Assert ($q.Groups.Count -eq 1)                                          'langage : expression « mot de passe » = 1 notion'
Assert (@($q.Groups[0]) -contains 'mdp')                                'langage : synonyme mdp'
$q = Resolve-BtQuery '"erreur 0x80070005" outlook'
Assert ($q.Phrases -contains 'erreur 0x80070005')                       'langage : expression exacte conservée'
Assert ((Format-BtKeywordClause $q) -match 'text ~ "\\"erreur 0x80070005\\""') 'langage : expression exacte en CQL'
$q = Resolve-BtQuery 'imprimer imprimante'
Assert ($q.Groups.Count -eq 1)                                          'langage : notions voisines fusionnées'
$q = Resolve-BtQuery 'CIP'
Assert (@($q.Groups[0]) -contains 'cip*')                               'langage : sigle court -> variante cip*'
Assert ((Get-BtStem 'déconnexions') -eq 'déconnex*')                     'langage : racine des mots longs'
Assert ($null -eq (Get-BtStem 'vpn'))                                   'langage : pas de racine pour un mot court'
$q = Resolve-BtQuery 'alpha beta gamma delta epsilon zeta eta'
Assert ($q.Groups.Count -le 5)                                          'langage : 5 notions au plus'
$q = Resolve-BtQuery ''
Assert ($q.Groups.Count -eq 0 -and $q.Keywords -eq '')                  'langage : saisie vide sans erreur'

# --- Format-BtKeywordClause / Get-BtCql ---
$q = Resolve-BtQuery 'vpn déconnecte'
$strict = Format-BtKeywordClause $q
$relax = Format-BtKeywordClause $q -Relaxed
Assert ($strict -match '\) AND \(|" AND \(')                            'cql : strict = ET entre notions'
Assert ($relax -match ' OR ' -and $relax -notmatch ' AND ')             'cql : élargi = OU entre notions'
Assert ((Format-BtKeywordClause $q -Field title) -notmatch 'text ~')    'cql : clause titre sur title uniquement'
$cql = Get-BtCql (New-TestCtx) $q
Assert ($cql -like 'type in (page) AND (*')                             'cql : consignes (pages) seulement'
Assert ($cql -notmatch 'ORDER BY')                                      'cql : tri pertinence sans ORDER BY'
Assert ((Get-BtCql (New-TestCtx 'recent') $q) -like '* ORDER BY lastmodified DESC') 'cql : tri par date'
Assert ((Get-BtCql (New-TestCtx) $null -Recent) -eq 'type in (page) ORDER BY lastmodified DESC') 'cql : récents de l''accueil'
Assert ((Get-BtCql (New-TestCtx) $q -TitleOnly) -match 'title ~')       'cql : bloc titre'
Assert ((Get-BtCql (New-TestCtx) $q -TitleOnly -Relaxed) -eq '')        'cql : pas de bloc titre en relance élargie'
Assert ((Get-BtCql (New-TestCtx 'relevance' 'blogpost') $q) -like 'type in (blogpost)*') 'cql : filtre de type'
$n = Resolve-BtQuery 'nouvelles fiches vpn ce mois'
Assert ((Get-BtCql (New-TestCtx) $n) -match 'lastmodified >= now\("-30d"\).*ORDER BY lastmodified DESC') 'cql : nouveautés filtrées et triées par date'

# --- État : historique et épingles (state.json temporaire) ---
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("bt-test-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    $st = New-BtState (Join-Path $tmp 'state.json')
    Assert ($st.Sort -eq 'relevance' -and $st.History.Count -eq 0) 'état : valeurs par défaut'
    foreach ($i in 1..20) { Add-BtHistory $st "requête $i" }
    Add-BtHistory $st 'REQUÊTE 20'
    Assert ($st.History.Count -eq 15)                               'état : historique borné à 15'
    Assert ($st.History[0] -eq 'REQUÊTE 20' -and @($st.History | Where-Object { $_ -ieq 'requête 20' }).Count -eq 1) 'état : doublon remonté, sans copie'
    Add-BtHistory $st '   '
    Assert ($st.History[0] -eq 'REQUÊTE 20')                        'état : saisie vide ignorée'
    $item = @{ id = '42'; title = ("a" + [char]1 + "vpn" + [char]2 + "b"); url = 'https://confluence.apps.eul.sncf.fr/x'; space = 'KM'; type = 'page' }
    Assert (Switch-BtPin $st $item)                                 'état : épingler'
    Assert ($st.Pins[0].title -eq 'avpnb')                          'état : titre épinglé sans marqueurs de surlignage'
    Assert (-not (Switch-BtPin $st $item))                          'état : désépingler'
    Assert (-not (Switch-BtPin $st @{ url = '' }))                  'état : élément sans URL ignoré'
    $st.Sort = 'recent'; [void](Switch-BtPin $st $item); Save-BtState $st
    $re = New-BtState (Join-Path $tmp 'state.json')
    Assert ($re.Sort -eq 'recent' -and $re.Pins.Count -eq 1 -and $re.History.Count -eq 15) 'état : relu à l''identique'
    $raw = Get-Content -LiteralPath (Join-Path $tmp 'state.json') -Raw
    Assert ($raw -notmatch '(?i)cookie|token|jeton|password')       'état : aucun identifiant dans state.json'
    [IO.File]::WriteAllText((Join-Path $tmp 'state.json'), '{ illisible')
    Assert ((New-BtState (Join-Path $tmp 'state.json')).Pins.Count -eq 1) 'état : fichier corrompu -> copie de secours relue (épinglés conservés)'
    [IO.File]::WriteAllText((Join-Path $tmp 'state.json'), '{ illisible')
    Remove-Item -LiteralPath (Join-Path $tmp 'state.json.bak') -Force -ErrorAction SilentlyContinue
    Assert ((New-BtState (Join-Path $tmp 'state.json')).Sort -eq 'relevance') 'état : fichier et secours illisibles -> valeurs par défaut'
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }

# --- Signatures des versions (application ET lanceur) ---
$rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider 2048
$sign = { param($v, $h) [Convert]::ToBase64String($rsa.SignData([Text.Encoding]::UTF8.GetBytes("BiblioTech-Widget|$v|$h"), 'SHA256')) }
$sha = 'A' * 64
$sig = & $sign '9.9.9' $sha
$tctx = @{ Config = @{ ReleasePublicKey = $rsa.ToXmlString($false) } }
Assert (Test-BtReleaseSignature $tctx '9.9.9' $sha $sig)            'signature : version signée acceptée'
Assert (-not (Test-BtReleaseSignature $tctx '9.9.10' $sha $sig))    'signature : version modifiée refusée'
Assert (-not (Test-BtReleaseSignature $tctx '9.9.9' ('B' * 64) $sig)) 'signature : empreinte modifiée refusée (autre zip)'
Assert (-not (Test-BtReleaseSignature $tctx '9.9.9' $sha ''))       'signature : absente refusée'
Assert (-not (Test-BtReleaseSignature $tctx '9.9.9' $sha 'pas-du-base64!')) 'signature : illisible refusée sans exception'
$other = New-Object System.Security.Cryptography.RSACryptoServiceProvider 2048
$sigOther = [Convert]::ToBase64String($other.SignData([Text.Encoding]::UTF8.GetBytes("BiblioTech-Widget|9.9.9|$sha"), 'SHA256'))
Assert (-not (Test-BtReleaseSignature $tctx '9.9.9' $sha $sigOther)) 'signature : autre clé refusée'
Assert (-not (Test-BtReleaseSignature @{ Config = @{ ReleasePublicKey = '' } } '9.9.9' $sha $sig)) 'signature : sans clé publique, tout est refusé'

# Le lanceur (launcher\bootstrap.ps1) a sa propre copie de la clé et de la vérification :
# on les extrait par l'analyseur, sans exécuter le lanceur.
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\launcher\bootstrap.ps1'), [ref]$null, [ref]$null)
$keyAst = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$ReleasePublicKey' }, $true)
$fnAst = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-ReleaseSignature' }, $true)
Assert ($keyAst -and $fnAst)                                        'lanceur : clé et vérification trouvées'
$launcherKey = $keyAst.Right.Extent.Text.Trim("'")
Assert ($launcherKey -eq $Config.ReleasePublicKey)                  'lanceur : même clé publique que l''application'
. ([ScriptBlock]::Create($fnAst.Extent.Text))
$ReleasePublicKey = $rsa.ToXmlString($false)
Assert (Test-ReleaseSignature '9.9.9' $sha $sig)                    'lanceur : version signée acceptée'
Assert (-not (Test-ReleaseSignature '9.9.10' $sha $sig))            'lanceur : version modifiée refusée'
Assert (-not (Test-ReleaseSignature '9.9.9' $sha $sigOther))        'lanceur : autre clé refusée'

# Manifeste publié (latest.json du dépôt) : signé par la vraie clé de l'éditeur.
$lj = Join-Path $PSScriptRoot '..\latest.json'
if (Test-Path -LiteralPath $lj) {
    $m = Get-Content -LiteralPath $lj -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert (Test-BtReleaseSignature @{ Config = $Config } ([string]$m.version) ([string]$m.sha256) ([string]$m.sig)) "manifeste : latest.json ($($m.version)) signé par la clé de l'éditeur"
    Assert ([string]$m.sha256 -match '^[0-9A-F]{64}$')              'manifeste : empreinte SHA-256 au bon format'
}

# --- Langage courant : pertinence (1.1.27) ---
function Get-TestHeads([string]$Q) { return (@((Resolve-BtQuery $Q).Groups | ForEach-Object { $_[0] }) -join '|') }
Assert ((Get-TestHeads 'windows 11') -eq 'windows|11')                  'langage : numéro de version conservé (windows 11)'
Assert ((Get-TestHeads 'erreur 1603') -eq 'erreur|1603')                'langage : code d''erreur numérique conservé'
Assert (@((Resolve-BtQuery 'office 365').Groups[1]).Count -eq 1)        'langage : nombre cherché tel quel (pas de 365*)'
Assert ((Get-TestHeads 'appel au niveau 2') -eq 'appel|niveau')         'langage : chiffre isolé ignoré'
Assert ((Get-TestHeads 'vpn coupe depuis 15 minutes') -eq 'vpn|coupe')  'langage : durée ignorée (15 minutes)'
Assert ((Get-TestHeads 'comment puis-je installer teams') -eq 'installer|teams') 'langage : « puis-je » ignoré'
Assert ((Get-TestHeads 'peut-on imprimer en couleur') -eq 'imprimer|couleur') 'langage : « peut-on » ignoré'
Assert ((Get-TestHeads 'le vpn fonctionne-t-il à domicile') -eq 'vpn|fonctionne|domicile') 'langage : « -t-il » retiré, verbe conservé'
Assert ((Get-TestHeads 'prendre rendez-vous') -eq 'prendre|rendez-vous') 'langage : « rendez-vous » intact'
Assert ((Get-TestHeads 'add-on outlook') -eq 'add-on|outlook')          'langage : « add-on » intact'
Assert ((Get-TestHeads 'badge -- perdu -') -eq 'badge|perdu')           'langage : tirets isolés ignorés'
Assert ((Get-TestHeads 'accès badge') -eq 'accès|badge')                'langage : « accès badge » = 2 notions exigées'
$q = Resolve-BtQuery 'accès badge'
Assert (@($q.Groups[1]) -notcontains 'accès')                           'langage : une notion saisie n''est plus la variante d''une autre'
Assert ((Get-TestHeads 'internet wifi') -eq 'internet|wifi')            'langage : « internet wifi » = 2 notions'
Assert ((Resolve-BtQuery 'mail outlook').Groups.Count -eq 1)            'langage : vrais synonymes toujours fusionnés (mail outlook)'
Assert ((Resolve-BtQuery 'mail email').Groups.Count -eq 1)              'langage : vrais synonymes toujours fusionnés (mail email)'
Assert ((Resolve-BtQuery 'mdp mot de passe').Groups.Count -eq 1)        'langage : vrais synonymes toujours fusionnés (mdp)'
Assert ($null -eq (Get-BtStem '0x80070005'))                            'langage : pas de racine pour un code'
Assert ((Resolve-BtQuery 'casque plantronics').Intent -eq '')           'langage : « Plantronics » n''est pas un incident'
Assert ((Resolve-BtQuery 'teams plante').Intent -eq 'incident')         'langage : « plante » reste un incident'
Assert ((Format-BtKeywordClause (Resolve-BtQuery 'à quoi ?')) -eq 'text ~ "à quoi"') 'cql : caractères spéciaux de Lucene retirés du repli'

# --- Fonctions du point d'entrée et de l'interface, extraites par l'analyseur (le script
#     lui-même démarrerait l'application) ; affichage neutralisé. ---
function Import-TestFunctions([string]$File, [string[]]$Names) {
    $t = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $app $File), [ref]$null, [ref]$null)
    foreach ($n in $Names) {
        $f = $t.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }.GetNewClosure(), $true)
        if ($f) { Invoke-Expression ($f.Extent.Text -replace ('^function\s+' + [regex]::Escape($n)), "function script:$n") } else { Assert $false "fonction $n introuvable dans $File" }
    }
}
Import-TestFunctions 'BiblioTechWidget.ps1' @('Request-BtSearch', 'Step-BtSearch', 'Complete-BtSearch', 'Complete-BtInfo')
Import-TestFunctions 'lib\BtUi.ps1' @('Format-BtDate')
Import-TestFunctions 'lib\BtHome.ps1' @('Step-BtHome')
$script:BtKidsJs = '__P__'; $script:BtKidsPollJs = 'window.__btKids'      # (constantes du même fichier)
Import-TestFunctions 'lib\BtWindow.ps1' @('Invoke-BtAction')
$script:reconnects = 0
function Render-BtResults { }; function Render-BtFilters { }; function Set-BtStatus { }; function Set-BtAuthState { }; function Hide-BtAuthWindow { }
function Get-BtHomeView { }; function Invoke-BtReconnect { $script:reconnects++ }
# Faux navigateur : même contrat que CoreWebView2 (tâches déjà terminées) ; Answer = réponse aux sondes.
function New-TestWebView([string]$Answer) {
    $cw = [pscustomobject]@{ Source = $Config.BaseUrl + '/x'; Answer = $Answer; Scripts = (New-Object System.Collections.ArrayList); Urls = (New-Object System.Collections.ArrayList) }
    $cw | Add-Member ScriptMethod ExecuteScriptAsync { param($js) [void]$this.Scripts.Add($js); [pscustomobject]@{ IsCompleted = $true; Result = $this.Answer } }
    $cw | Add-Member ScriptMethod Navigate { param($u) [void]$this.Urls.Add($u) }
    return [pscustomobject]@{ CoreWebView2 = $cw; Source = $null }
}
function New-TestAppCtx([string]$Answer = '{"state":"PENDING"}') {
    $c = New-TestCtx
    $c.Demo = $false; $c.Ready = $true; $c.WebView = New-TestWebView $Answer; $c.Categ = @{ AutoAt = $null }; $c.UserName = ''; $c.SpaceName = ''
    $c.Search = @{ Probe = (New-BtProbe 'search'); Pending = $null; PendingRecent = $null; Active = $null; Typed = ''; DebounceAt = $null; ShownQuery = ''; Fresh = $false
                   Analysis = $null; Relaxed = $false; TitleIds = @(); ShowN = 25; Results = @(); Total = 0; More = $false; Error = $null; MoreError = $null; NextStart = 0
                   LastVia = ''; LastMs = 0; Recent = @(); RecentError = $null }
    return $c
}
function New-TestItems([int[]]$Ids) { return @($Ids | ForEach-Object { [pscustomobject]@{ id = "$_"; type = 'page'; title = "t$_"; url = "https://x.fr/$_" } }) }

# Recherche saisie pendant la connexion : jamais remplacée par les récents de l'accueil.
$c = New-TestAppCtx; $c.Ready = $false
Request-BtSearch $c 'vpn' 0 'search'
Complete-BtInfo $c ([pscustomobject]@{ state = 'OK'; user = 'u'; fullName = 'U'; space = '' })
Step-BtSearch $c
Assert ($c.Search.Active.Kind -eq 'search' -and $c.Search.Active.Query -eq 'vpn') 'recherche : saisie pendant la connexion lancée dès la session ouverte'
Complete-BtSearch $c $c.Search.Active ([pscustomobject]@{ state = 'OK'; items = (New-TestItems 1); total = 1; more = $false; next = 1; via = 't'; ms = 1 })
Step-BtSearch $c
Assert ($c.Search.Active.Kind -eq 'recent')                             'recherche : récents de l''accueil chargés ensuite'
$c = New-TestAppCtx; Request-BtSearch $c '' 0 'recent'; Request-BtSearch $c '' 0 'search'; Step-BtSearch $c
Assert ($c.Search.Active.Kind -eq 'recent')                             'recherche : effacer la saisie ne supprime pas les récents en attente'
$c = New-TestAppCtx; Request-BtSearch $c 'vpn' 0 'search'; Step-BtSearch $c
Complete-BtSearch $c $c.Search.Active ([pscustomobject]@{ state = 'AUTH'; error = 'HTTP 401' })
Request-BtSearch $c '' 0 'recent'; Step-BtSearch $c
Assert ($c.Search.Active.Query -eq 'vpn')                               'recherche : relancée après une session expirée'

# Pagination : position de la liste principale, et non nombre de fiches affichées.
$c = New-TestAppCtx; Request-BtSearch $c 'vpn' 0 'search'; Step-BtSearch $c
Complete-BtSearch $c $c.Search.Active ([pscustomobject]@{ state = 'OK'; items = (New-TestItems (41..70 + 1..20)); titleIds = @(41..70); total = 60; more = $true; next = 20; via = 't'; ms = 1 })
$c.Search.ShowN = 50; Invoke-BtAction $c 'more'
Assert ($c.Search.Pending.Start -eq 20)                                 'pagination : la page suivante reprend à 20, pas à 50'
Step-BtSearch $c
Complete-BtSearch $c $c.Search.Active ([pscustomobject]@{ state = 'OK'; items = (New-TestItems (41..60)); total = 60; more = $true; next = 40; via = 't'; ms = 1 })
Assert ($c.Search.Pending.Start -eq 40)                                 'pagination : page sans fiche nouvelle -> page suivante demandée d''office'
Step-BtSearch $c
Complete-BtSearch $c $c.Search.Active ([pscustomobject]@{ state = 'OK'; items = (New-TestItems (20..30)); total = 60; more = $false; next = 60; via = 't'; ms = 1 })
$ids = @($c.Search.Results | ForEach-Object { $_.id })
Assert ($ids.Count -eq 60 -and @($ids | Sort-Object -Unique).Count -eq 60) 'pagination : aucun doublon'
$c.Search.More = $true; $c.Search.NextStart = 60; Request-BtSearch $c 'vpn' 60 'search' -Force; Step-BtSearch $c
Complete-BtSearch $c $c.Search.Active ([pscustomobject]@{ state = 'ERROR'; error = 'HTTP 500' })
Assert (-not $c.Search.Error -and $c.Search.MoreError -and $c.Search.Results.Count -eq 60) 'pagination : un échec garde les résultats affichés'

# Sondes : page rechargée ou navigateur arrêté -> signalé tout de suite (pas d'attente du délai).
$c = New-TestAppCtx 'null'; $p = New-BtProbe 'x'
Start-BtProbe $c $p 'kick' 'window.__x' 900 'id1'; [void](Step-BtProbe $c $p); $r = Step-BtProbe $c $p
Assert ($r -and $r.state -eq 'LOST' -and $p.Phase -eq '')               'sonde : résultat disparu (page rechargée) -> LOST immédiat'
$c = New-TestAppCtx; Start-BtProbe $c $p 'kick' 'window.__x' 900 'id1'; [void](Step-BtProbe $c $p)
Assert ($null -eq (Step-BtProbe $c $p))                                 'sonde : résultat en préparation -> on attend'
$c.WebView = [pscustomobject]@{ CoreWebView2 = $null }
$r = try { Step-BtProbe $c $p } catch { $null }
Assert ($r -and $r.state -eq 'LOST')                                    'sonde : navigateur arrêté -> LOST sans exception'
$c = New-TestAppCtx; Request-BtSearch $c 'vpn' 0 'search'; Step-BtSearch $c; $id1 = $c.Search.Active.Id
Complete-BtSearch $c $c.Search.Active ([pscustomobject]@{ state = 'LOST'; error = 'x' })
Assert ($c.Search.Pending.Query -eq 'vpn' -and $c.Search.Pending.Id -ne $id1 -and -not $c.Search.Error) 'recherche : perdue -> relancée une fois avec un nouvel identifiant'
for ($i = 0; $i -lt 4 -and $c.Search.Pending; $i++) { $c.Search.Pending.NotBefore = $null; Step-BtSearch $c; Complete-BtSearch $c $c.Search.Active ([pscustomobject]@{ state = 'LOST'; error = 'x' }) }
Assert ($c.Search.Error -and -not $c.Search.Pending)                    'recherche : perdue à répétition -> erreur affichée, pas de boucle'

# Navigation vers l'adresse déjà affichée : WebView2 ignore Source = même adresse.
$wv = New-TestWebView ''; Set-BtWebUrl $wv 'https://confluence.apps.eul.sncf.fr/x'
Assert ($wv.CoreWebView2.Urls.Count -eq 1)                              'navigation : adresse identique réellement rechargée'
$wv = [pscustomobject]@{ CoreWebView2 = $null; Source = $null }; Set-BtWebUrl $wv 'https://a.fr/'
Assert ($wv.Source -eq [uri]'https://a.fr/')                            'navigation : avant initialisation, adresse mémorisée'

# Rubrique de l'accueil : un délai dépassé affiche une erreur (et non un chargement sans fin).
$c = New-TestAppCtx; $c.Browse = $false
$c.Home = @{ Probe = (New-BtProbe 'home'); At = (Get-Date); Kids = @{}; KidWant = @{ Id = '77'; Title = 'R' }; KidProbe = (New-BtProbe 'kids'); KidId = ''; KidPid = ''; Nav = (New-Object System.Collections.ArrayList) }
Step-BtHome $c; Step-BtHome $c; $c.Home.KidProbe.Deadline = (Get-Date).AddSeconds(-1); Step-BtHome $c
Assert ($c.Home.Kids['77'].Error)                                       'accueil : rubrique sans réponse -> erreur affichée'

# Dates relatives : arrondi vers le bas.
Assert ((Format-BtDate (Get-Date).AddMinutes(-59.7).ToString('o') '') -eq 'il y a 59 min') 'date : 59 min 42 s -> 59 min (pas 60)'
Assert ((Format-BtDate (Get-Date).AddHours(-23.8).ToString('o') '') -eq 'il y a 23 h')     'date : 23 h 48 -> 23 h (pas 24)'

# Effacer l'historique : aucune trace, y compris dans la copie de secours.
$tmpH = Join-Path ([IO.Path]::GetTempPath()) ('bt-hist-' + [guid]::NewGuid().ToString('N')); [void][IO.Directory]::CreateDirectory($tmpH)
try {
    $c = New-TestAppCtx; $c.State = New-BtState (Join-Path $tmpH 'state.json')
    Add-BtHistory $c.State 'recherche-confidentielle'; Add-BtHistory $c.State 'autre'
    Invoke-BtAction $c 'clearHistory'
    $left = @(Get-ChildItem -LiteralPath $tmpH -File | Where-Object { [IO.File]::ReadAllText($_.FullName) -match 'recherche-confidentielle' })
    Assert ($left.Count -eq 0 -and (Test-Path (Join-Path $tmpH 'state.json'))) 'état : historique effacé -> aucune trace dans la copie de secours'
} finally { Remove-Item -LiteralPath $tmpH -Recurse -Force -ErrorAction SilentlyContinue }

# --- Tableau de bord : périmètre (1.1.28, pôles et titre exact 1.1.29) ---
Import-TestFunctions 'lib\BtDashboard.ps1' @('Get-BtDashScope', 'ConvertTo-BtTitleKey')
function New-TestLink($t, $u, $id, $ext) { return [pscustomobject]@{ t = $t; u = $u; id = $id; ext = $ext } }
function Get-TestNames($sc) { return (@($sc.Pages) | ForEach-Object { $_.t }) -join '|' }
Assert ((ConvertTo-BtTitleKey '💻 TAM / GESTIONNAIRE EN PRODUCTION') -eq (ConvertTo-BtTitleKey $Config.DashScopeTitle)) 'périmètre : casse, émoji et ponctuation du titre ignorés'
Assert ((ConvertTo-BtTitleKey 'Pole Bureautique – Demandes') -eq (ConvertTo-BtTitleKey 'Pôle Bureautique - Demandes'))  'périmètre : accents et type de tiret ignorés'
Assert ((ConvertTo-BtTitleKey 'Pôle Bureautique - Incidents') -ne (ConvertTo-BtTitleKey 'Pôle Bureautique - Demandes')) 'périmètre : pôle voisin distingué'
$b = $Config.BaseUrl; $c = New-TestAppCtx
$c.Config = @{ BaseUrl = $b; HomePageId = '500662444'; DashScopeTitle = $Config.DashScopeTitle; DashScopePages = @(); DashScopeRubrics = @() }
$c.Home = @{ Rubrics = @(); Sections = @(
    [pscustomobject]@{ title = 'Débuter avec Biblio-TECH'; links = @((New-TestLink 'Aide' "$b/pages/1" '1' $false)) },
    [pscustomobject]@{ title = 'Commentaires TAM'; links = @((New-TestLink 'Autre section TAM' "$b/pages/2" '2' $false)) },
    [pscustomobject]@{ title = 'TAM / Gestionnaire en Production'; links = @(
        (New-TestLink 'Guides TAMs' "$b/pages/6001" '6001' $false), (New-TestLink 'Guides (bis)' "$b/pages/6001" '6001' $false),
        (New-TestLink 'u-DOM' "$b/display/UDOM" '' $false), (New-TestLink 'Teams' 'https://teams.microsoft.com/x' '' $true),
        (New-TestLink 'Accueil' "$b/pages/500662444" '500662444' $false), (New-TestLink 'Piège' 'https://evil.fr/pages/9' '9' $false)) }) }
$sc = Get-BtDashScope $c
Assert ((Get-TestNames $sc) -eq 'Guides TAMs|u-DOM' -and -not $sc.Missing.Count) 'périmètre : section TAM exacte seulement (ni autre section TAM, ni doublon, ni lien externe, ni autre site)'
Assert (@($sc.Pages | Where-Object { $_.id -eq '500662444' }).Count -eq 0) 'périmètre : page d''accueil exclue (elle couvrirait tout le site)'
$c.Config.DashScopeRubrics = $Config.DashScopeRubrics
$c.Home.Rubrics = @([pscustomobject]@{ id = '7001'; title = '🖥️ Pôle Postes Métier' }, [pscustomobject]@{ id = '7002'; title = 'Pôle Bureautique - Demandes' }, [pscustomobject]@{ id = '7003'; title = 'Pôle Réseau' })
$sc = Get-BtDashScope $c
Assert (($sc.Pages | ForEach-Object { $_.id }) -join '|' -eq '6001||7001|7002') 'périmètre : les deux pôles s''ajoutent à la section TAM, sans les autres rubriques'
$c.Home.Rubrics = @($c.Home.Rubrics | Select-Object -First 1)
$sc = Get-BtDashScope $c
Assert ((@($sc.Pages | Where-Object { $_.find }) | ForEach-Object { $_.t }) -join '|' -eq 'Pôle Bureautique - Demandes') 'périmètre : pôle absent des rubriques lues -> recherché par son titre'
$c.Home.Sections = @($c.Home.Sections | Select-Object -First 2)
$sc = Get-BtDashScope $c
Assert (($sc.Missing -join '|') -eq $Config.DashScopeTitle -and $sc.Pages[0].id -eq '7001') 'périmètre : section TAM absente -> signalée, pôles conservés'
$c.Config.DashScopeRubrics = @()
Assert (@((Get-BtDashScope $c).Pages).Count -eq 0) 'périmètre : rien de trouvé -> vide (jamais tout le site)'
$c.Config.DashScopePages = @('6001', '7) OR type = page', '6002')
$sc = Get-BtDashScope $c
Assert ((($sc.Pages | ForEach-Object { $_.id }) -join '|') -eq '6001|6002' -and -not $sc.Missing.Count) 'périmètre : pages fixées dans config.ps1, identifiants numériques seulement'

# --- Lancements par chemin absolu (1.1.26) : aucun programme Windows appelé par son nom ---
$root = Join-Path $PSScriptRoot '..'
$byName = @(Get-ChildItem -LiteralPath $root -Recurse -File | Where-Object { $_.Extension -in '.ps1', '.vbs', '.cmd' } |
    Where-Object { $_.FullName -notmatch '\\(dist|Archives|tests)\\' } |
    Select-String -Pattern "Start-Process\s+(-FilePath\s+)?'?(powershell|wscript|cscript|notepad|explorer|cmd)(\.exe)?'?\s", '^\s*(start\s+""\s+)?(powershell|wscript)(\.exe)?\s', 'cmd = "(powershell|wscript)')
Assert ($byName.Count -eq 0)                                        ("lancement : chemins absolus partout" + $(if ($byName.Count) { ' -> ' + (($byName | ForEach-Object { "$($_.Filename):$($_.LineNumber)" }) -join ', ') }))

Write-Host ''
if ($script:fail) { Write-Host "$($script:fail) échec(s) sur $($script:count) vérifications" -ForegroundColor Red; exit 1 }
Write-Host "Tous les tests passent ($($script:count) vérifications)" -ForegroundColor Green
