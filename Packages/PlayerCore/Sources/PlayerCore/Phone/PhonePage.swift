import Foundation

/// The HTML of the phone page: an overview (import field and tiles) and one short view per section.
///
/// All views are in one document and in one form (`/submit`). The script shows the view named by the URL fragment, so
/// the anchors of the QR codes (`PhoneSection`) open their view directly, and what was typed in one view is still there
/// (and still sent) after changing to another. Without the script every section is shown, one below the other.
extension PhoneInputPage {
    func page(profileName: String, note: String?, importNote: String? = nil, lookNote: String? = nil,
              lookUnknown: String? = nil, home: PhoneHomeState = .empty,
              backupBlocked: Bool = false, requestWaiting: Bool = false,
              nuvio: PhoneNuvioState = .signedOut, nuvioNote: String? = nil) -> String {
        var msg: String
        switch note {
        case nil, "home", "home0": msg = ""   // the answer to „Startseite ordnen“ stands in its own section
        case "leer": msg = "<p class=ok>Nichts ausgefüllt.</p>"
        case "1": msg = "<p class=ok>✓ An den Fernseher geschickt. Das Ergebnis siehst du dort.</p>"
        case let n?: msg = "<p class=ok>✓ \(Self.escape(n)) Eingaben an den Fernseher geschickt. Das Ergebnis siehst du dort.</p>"
        }
        if let t = importNote.flatMap(PhoneImportDetect.noteText) { msg += "<p class=ok>\(Self.escape(t))</p>" }
        if let t = Self.lookText(lookNote, unknown: lookUnknown) { msg += "<p class=ok>\(Self.escape(t))</p>" }
        if backupBlocked { msg += "<p class=ok>\(Self.blockedText)</p>" }
        if requestWaiting { msg += "<p class=ok>\(Self.busyText)</p>" }

        let nuvioTile = switch nuvio {
        case .signedOut: "Nicht angemeldet"
        case .connected: "Verbunden"
        case .busy: "Anmeldung läuft"
        }
        let rows = home.shown.count == 1 ? "1 Reihe" : "\(home.shown.count) Reihen"
        let hidden = home.hidden.isEmpty ? "" : ", \(home.hidden.count) ausgeblendet"
        let body = """
        \(Self.symbols)<div id=msg>\(msg)</div>
        <form id=mainform method=post action="/submit">
        <div id=start class=view>
        <div class=top><h1>Player</h1><span class=hint>Profil: \(Self.escape(profileName))</span></div>
        <section id=\(PhoneSection.quickImport.rawValue)><label>Link oder Code einfügen\
        <textarea name=import autocapitalize=off autocorrect=off spellcheck=false placeholder="Addon, Liste, Sammlung, Aussehen …"></textarea></label>\(Self.sendButton)</section>
        <nav class=tiles>
        <a class="tile wide" href="#\(PhoneSection.home.rawValue)">\(Self.icon("home"))<span>Startseite ordnen<small>\(rows)\(hidden)</small></span>\(Self.icon("right"))</a>
        \(tile(.keys, "key", "Trakt, TMDB …"))\(tile(.addon, "addon", "Hinzufügen"))
        \(tile(.nuvio, "user", nuvioTile))\(tile(.look, "look", "Übernehmen"))
        \(tile(.backup, "save", "Sichern, laden"))\(tile(.system, "sliders", "Update, Fern-Log"))
        </nav></div>
        \(view(.addon, Self.field("addon", "Adresse des Addons", "https://…/manifest.json", area: true) + Self.sendBar))
        \(view(.keys, """
        <p class=hint>Dienst antippen und Schlüssel einfügen.</p><div class=group>
        \(Self.fold("TMDB", Self.field("key_tmdb", "API-Key")))
        \(Self.fold("Trakt", hint: "Client ID und Client Secret", Self.field("key_trakt_id", "Client ID") + Self.field("key_trakt_secret", "Client Secret")))
        \(Self.fold("Simkl", Self.field("key_simkl_id", "Client ID")))
        \(Self.fold("MDBList", Self.field("key_mdblist", "API-Key")))
        \(Self.fold("TorBox", hint: "Bibliothek „Meine TorBox-Dateien“", Self.field("key_torbox", "API-Key")))
        </div>\(Self.sendBar)
        """))
        \(view(.nuvio, nuvioSection(nuvio, note: nuvioNote)))
        \(view(.home, """
        \(orderSection(home, note: note))
        <h3>Reihen hinzufügen</h3><div class=group>
        \(Self.fold("Liste oder Sammlung", hint: "TMDB, Trakt, Widget-Export, Preview Pack", Self.field("row_import", "Link oder Code", "https://…", area: true) + Self.sendButton))
        \(Self.fold("Fusion-Kit", hint: "„Copy JSON URL“ einfügen", Self.field("kit_url", "Adresse des Kits", "https://…json")
            + "<p class=hint>Braucht meist die Trakt Client ID. <a href=\"\(FusionKitCatalog.siteURL)\">Kit-Katalog öffnen</a></p>" + Self.sendButton))
        </div>
        """))
        \(view(.look, "<p class=hint>Ändert nur das Aussehen dieses Profils.</p>" + Self.field("look_json", "Exportierte Datei aus dem Konfigurator", "{…}", area: true) + Self.sendBar))
        \(view(.backup, backupBlocked ? "<p class=hint>\(Self.blockedText)</p>" : Self.backupBody))
        \(view(.system, """
        <div class=group>
        \(Self.fold("App-Update", hint: "Adresse von atvloadly (Pi)", Self.field("key_atvloadly", "Adresse", "http://pi-name.local:5533")))
        \(Self.fold("Fern-Log", hint: "Gemeinsames Geheimnis", Self.field("key_playerlog", "Dasselbe wie PLAYERLOG_SECRET am Log-Rechner")))
        \(Self.fold("Bewertungs-Icons", hint: "Eigener Satz, nur https", Self.field("icon_set", "JSON-Adresse", "https://…/icons.json")))
        </div>\(Self.sendBar)
        """))
        </form>
        <form id=homeform method=post action="/home"></form>\(nuvio == .signedOut ? "<form id=nuvioform method=post action=\"\(Self.nuvioPath)\" autocomplete=off></form>" : "")
        <dialog id=sheet></dialog><div id=toast role=status></div>
        <script>\(Self.viewScript)\(Self.orderScript)\(Self.fileScript)</script>
        <script>\(PhoneSealScript.source)</script>
        """
        return Self.html("Player · \(Self.escape(profileName))", body, heading: false)
    }

    // MARK: Building blocks

    static func icon(_ name: String) -> String { "<svg aria-hidden=true><use href=\"#i-\(name)\"/></svg>" }

    static func field(_ name: String, _ label: String, _ placeholder: String = "", area: Bool = false) -> String {
        let common = "name=\(name) autocomplete=off autocapitalize=off autocorrect=off spellcheck=false placeholder=\"\(placeholder)\""
        return "<label>\(label)" + (area ? "<textarea \(common)></textarea>" : "<input \(common)>") + "</label>"
    }

    static func fold(_ title: String, hint: String = "", _ body: String) -> String {
        "<details><summary><span>\(title)" + (hint.isEmpty ? "" : "<small>\(hint)</small>") + "</span>\(icon("down"))</summary><div class=in>\(body)</div></details>"
    }

    static let sendButton = "<button class=go data-send>An den Fernseher senden</button>"
    static let sendBar = "<div class=send>\(sendButton)</div>"

    func tile(_ s: PhoneSection, _ icon: String, _ hint: String) -> String {
        "<a class=tile href=\"#\(s.rawValue)\">\(Self.icon(icon))<span>\(s.title)<small>\(hint)</small></span></a>"
    }

    func view(_ s: PhoneSection, _ body: String) -> String {
        "<section class=view id=\(s.rawValue)><div class=bar><a href=\"#start\" aria-label=\"Zurück zur Übersicht\">\(Self.icon("left"))</a><h2>\(s.title)</h2></div>\(body)</section>"
    }

    static let backupBody = """
    <h3>Alle Profile herunterladen</h3>
    <a class="go quiet" href="/export">Ohne Schlüssel</a>
    <a class="go quiet" href="/export?secrets=1">Mit Schlüsseln, verschlüsselt</a>
    <p class=hint>Mit Schlüsseln: Bestätigung am Fernseher nötig.</p>
    <h3>Sicherung wiederherstellen</h3><p class=hint>Ersetzt alle Profile. Der Fernseher fragt vorher nach.</p>
    <label class="go quiet file"><span id=filename>Datei wählen</span>\
    <input type=file id=backupfile accept=".json,.enc,application/json,application/octet-stream"></label>
    <div class=group>\(fold("Text statt Datei", field("backup_json", "Inhalt der Sicherung", "{…}", area: true)))</div>\(sendBar)
    """

    /// plan_nuvio_konto T1: section „Nuvio-Konto“. The fields belong to the own form `nuvioform` (outside the main
    /// form, via `form=`), so „An den Fernseher senden“ never carries them. No field ever gets a `value`.
    func nuvioSection(_ state: PhoneNuvioState, note: String?) -> String {
        var out = ""
        switch note {
        case "gesendet": out += "<p class=ok>\(Self.nuvioSentText)</p>"
        case "leer": out += "<p class=ok>\(Self.nuvioEmptyText)</p>"
        default: break
        }
        switch state {
        case .signedOut:
            // T1b: the fields have no `name`, so no form ever submits them; the script posts only `sealed`.
            out += "<label>E-Mail<input form=nuvioform id=nv_email type=\"email\" autocomplete=off autocapitalize=off autocorrect=off spellcheck=false></label>"
            out += "<label>Passwort<input form=nuvioform id=nv_password type=\"password\" autocomplete=off></label>"
            out += "<p id=nv_fail class=ok\(note == "krypto" ? "" : " hidden")>\(PhoneSeal.failureText)</p>"
            out += "<noscript><p class=ok>\(PhoneSeal.failureText)</p></noscript>"
            out += "<p class=hint>\(Self.nuvioHintText)</p>"
            out += "<div class=send><button class=go form=nuvioform>Anmelden</button></div>"
        case .connected(let name):
            out += "<p>\(Self.nuvioConnectedText)</p>"
            if let name { out += "<p class=hint>Verbunden · \(Self.escape(name))</p>" }
        case .busy:
            out += "<p>\(Self.nuvioBusyText)</p>"
        }
        return out
    }

    /// Wave F-e: „Startseite ordnen“. The buttons belong to their own form (`form=homeform`), so typed text is not sent
    /// along when a row moves. Every row has one menu; the script shows it as a sheet, without the script it unfolds in
    /// place and each button reloads the page.
    func orderSection(_ home: PhoneHomeState, note: String?) -> String {
        var out = "<div id=order>"
        switch note {
        case "home": out += "<p class=ok>✓ Am Fernseher geändert.</p>"
        case "home0": out += "<p class=ok>Nichts geändert (Liste war veraltet, jetzt neu geladen).</p>"
        default: break
        }
        func button(_ op: String, _ content: String, _ label: String, disabled: Bool = false, confirm: String? = nil) -> String {
            "<button form=homeform name=op value=\"\(Self.escape(op))\" aria-label=\"\(label)\" title=\"\(label)\"\(disabled ? " disabled" : "")"
                + (confirm.map { " data-confirm=\"\(Self.escape($0))\"" } ?? "") + ">\(content)</button>"
        }
        func action(_ op: String, _ icon: String, _ label: String, disabled: Bool = false, confirm: String? = nil) -> String {
            button(op, Self.icon(icon) + label, label, disabled: disabled, confirm: confirm)
        }
        func text(_ r: PhoneHomeRow) -> String {
            "<span class=t>\(Self.escape(r.title))" + (r.detail.isEmpty ? "" : "<small>\(Self.escape(r.detail))</small>") + "</span>"
        }
        if home.shown.isEmpty {
            out += "<p>Keine Reihen auf der Startseite.</p>"
        } else {
            out += "<p class=hint>Am Griff ziehen oder „…“ antippen. Änderungen gelten sofort.</p><ol id=rowlist class=rows>"
            let last = home.shown.count - 1
            for (i, r) in home.shown.enumerated() {
                let id = Self.escape(r.id)
                out += "<li data-id=\"\(id)\"><span class=grip role=img aria-label=\"Ziehen zum Verschieben\">\(Self.icon("grip"))</span>\(text(r))"
                out += "<details class=menu><summary aria-label=\"Aktionen für \(Self.escape(r.title))\">\(Self.icon("dots"))</summary><div class=acts>"
                // Only absolute targets: a repeated move has no double effect.
                out += action("to:\(r.id):0", "top", "Ganz nach oben", disabled: i == 0)
                out += action("to:\(r.id):\(last)", "bottom", "Ganz nach unten", disabled: i == last)
                out += action("to:\(r.id):\(max(i - 1, 0))", "up", "Nach oben", disabled: i == 0)
                out += action("to:\(r.id):\(min(i + 1, last))", "downward", "Nach unten", disabled: i == last)
                out += action("hide:\(r.id)", "hide", "Ausblenden")
                out += action("delete:\(r.id)", "bin", "Löschen",
                              confirm: "„\(r.title)“ löschen? Die Reihe steht danach nicht unter „Ausgeblendet“.")
                out += "</div></details></li>"
            }
            out += "</ol>"
        }
        var folds = ""
        func list(_ id: String, _ title: String, _ hint: String, _ rows: [PhoneHomeRow], _ button: (PhoneHomeRow) -> String) {
            guard !rows.isEmpty else { return }
            folds += "<details id=\(id)><summary><span>\(title) (\(rows.count))<small>\(hint)</small></span>\(Self.icon("down"))</summary><ul class=more>"
                + rows.map { "<li>\(text($0))\(button($0))</li>" }.joined() + "</ul></details>"
        }
        list("hiddenrows", "Ausgeblendet", "Kommt unverändert unten wieder an", home.hidden) { button("restore:\($0.id)", "Einblenden", "Wieder einblenden") }
        list("morerows", "Weitere Reihen", "Hängt unten an", home.more) { button("show:\($0.id)", "Hinzufügen", "Hinzufügen") }
        return out + (folds.isEmpty ? "" : "<div class=group>\(folds)</div>") + "</div>"
    }

    // MARK: Scripts

    /// Views, the state of the send buttons and the short confirmation. The class `js` is set last: if anything here
    /// fails, the page stays the plain long one.
    static let viewScript = """
    (function(){var d=document,root=d.documentElement,form=d.getElementById('mainform'),msg=d.getElementById('msg'),first=true;
    function show(){var h=location.hash.slice(1).split('&')[0],e=h?d.getElementById(h):null,v=e&&e.closest('.view')||d.getElementById('start');
    d.querySelectorAll('.view').forEach(function(x){x.classList.toggle('on',x===v);});
    if(!first){msg.innerHTML='';window.scrollTo(0,0);}first=false;}
    function filled(box){return[].filter.call(box.querySelectorAll('input[name],textarea[name]'),function(x){return x.value.trim();}).length;}
    function count(){var n=filled(form);d.querySelectorAll('[data-send]').forEach(function(b){b.disabled=!n;b.textContent=n>1?n+' Eingaben senden':'An den Fernseher senden';});
    d.querySelectorAll('.tile').forEach(function(t){var s=t.querySelector('small'),v=d.getElementById(t.getAttribute('href').slice(1));
    if(!t.dataset.hint)t.dataset.hint=s.textContent;s.textContent=v&&filled(v)?'Noch nicht gesendet':t.dataset.hint;});}
    window.playerCount=count;show();count();
    window.addEventListener('hashchange',show);window.addEventListener('load',function(){setTimeout(function(){window.scrollTo(0,0);},0);});window.addEventListener('pageshow',count);form.addEventListener('input',count);
    form.addEventListener('submit',function(){var v=d.querySelector('.view.on');form.action='/submit'+(v&&v.id!=='start'?'#'+v.id:'');
    setTimeout(function(){d.querySelectorAll('[data-send]').forEach(function(b){b.disabled=true;b.textContent='Wird gesendet …';});},0);});
    var timer;window.playerToast=function(t){var e=d.getElementById('toast');e.textContent=t;e.classList.add('on');clearTimeout(timer);timer=setTimeout(function(){e.classList.remove('on');},2600);};
    root.classList.add('js');})();
    """

    /// Dragging (pointer events on the grip) and buttons without a reload: each move goes to /home by fetch, then only
    /// `#order` is replaced from the answer. The list is locked during a move; an error reloads the page instead of
    /// sending the move again. The document listens during a drag: moving the row in the document ends a pointer capture of
    /// its grip, and the grip would hear nothing after the first step. A row's menu opens as a sheet, deleting asks in the same sheet.
    static let orderScript = """
    (function(){var f=document.getElementById('homeform');if(!f||!window.fetch)return;var busy=false,sheet=document.getElementById('sheet');
    function reload(){location.replace('/?r='+Date.now()+'#order');}
    function send(op){if(busy)return;busy=true;var o=document.getElementById('order');if(o)o.classList.add('busy');
    fetch(f.action,{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:'op='+encodeURIComponent(op)})
    .then(function(r){if(!r.ok)throw 0;return r.text();}).then(function(h){var p=new DOMParser().parseFromString(h,'text/html'),n=p.getElementById('order'),o=document.getElementById('order');
    if(!n||!o)throw 0;var open=[].map.call(o.querySelectorAll('details[id][open]'),function(x){return x.id;}),note=n.querySelector('.ok');
    if(note&&window.playerToast){note.remove();window.playerToast(note.textContent);}o.replaceWith(n);
    open.forEach(function(id){var x=document.getElementById(id);if(x)x.open=true;});
    var a=document.querySelector('.wide small'),b=p.querySelector('.wide small');if(a&&b){a.textContent=b.textContent;delete a.closest('.tile').dataset.hint;if(window.playerCount)window.playerCount();}
    busy=false;bind();}).catch(function(){reload();});}
    function closeButton(t){var b=document.createElement('button');b.type='button';b.className='go quiet';b.textContent=t;b.onclick=function(){sheet.close();};return b;}
    function fill(title,nodes,close){sheet.textContent='';var h=document.createElement('h3');h.textContent=title;sheet.appendChild(h);nodes.forEach(function(n){sheet.appendChild(n);});sheet.appendChild(closeButton(close));}
    document.addEventListener('click',function(e){var b=e.target.closest('button[name=op]'),s=e.target.closest('.menu>summary');
    if(b){e.preventDefault();if(b.dataset.confirm){if(b.closest('#sheet')){var y=b.cloneNode(true),w=document.createElement('div');delete y.dataset.confirm;w.className='acts';w.appendChild(y);fill(b.dataset.confirm,[w],'Behalten');return;}
    if(!window.confirm(b.dataset.confirm))return;}if(sheet.open)sheet.close();send(b.value);return;}
    if(s&&sheet.showModal){e.preventDefault();if(busy)return;var li=s.closest('li');fill(li.querySelector('.t').firstChild.textContent,[li.querySelector('.acts').cloneNode(true)],'Abbrechen');sheet.showModal();return;}
    if(e.target===sheet)sheet.close();});
    function bind(){var list=document.getElementById('rowlist');if(!list)return;
    list.querySelectorAll('.grip').forEach(function(g){g.addEventListener('pointerdown',function(e){if(busy)return;var li=g.parentNode,kids=function(){return[].slice.call(list.children);},from=kids().indexOf(li),next=li.nextSibling;
    e.preventDefault();li.classList.add('drag');
    function move(ev){if(ev.pointerId!==e.pointerId)return;var y=ev.clientY,before=null,s=kids().filter(function(x){return x!==li;});
    for(var i=0;i<s.length;i++){var r=s[i].getBoundingClientRect();if(y<r.top+r.height/2){before=s[i];break;}}
    if(before!==li.nextElementSibling)list.insertBefore(li,before);if(y<60)window.scrollBy(0,-12);else if(y>window.innerHeight-60)window.scrollBy(0,12);}
    function end(ev){if(ev.pointerId!==e.pointerId)return;document.removeEventListener('pointermove',move);document.removeEventListener('pointerup',end);document.removeEventListener('pointercancel',end);li.classList.remove('drag');
    if(ev.type==='pointercancel'){list.insertBefore(li,next);return;}var to=kids().indexOf(li);if(to!==from)send('to:'+li.getAttribute('data-id')+':'+to);}
    document.addEventListener('pointermove',move);document.addEventListener('pointerup',end);document.addEventListener('pointercancel',end);});});}
    bind();})();
    """

    /// Task 1.4: a chosen backup file goes as text into the backup field (both formats are text).
    static let fileScript = """
    (function(){var i=document.getElementById('backupfile'),t=document.querySelector('textarea[name=backup_json]'),n=document.getElementById('filename');if(!i||!t||!window.FileReader)return;
    i.addEventListener('change',function(){var f=i.files&&i.files[0];if(!f)return;var r=new FileReader();r.onload=function(){t.value=r.result;n.textContent=f.name;if(window.playerCount)window.playerCount();};r.readAsText(f);});})();
    """

    // MARK: Frame

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Frame of every answer of the phone server. `heading` false: the body brings its own `h1`.
    static func html(_ title: String, _ body: String, refresh: Int? = nil, heading: Bool = true) -> String {
        """
        <!doctype html><html lang=de><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><meta name="referrer" content="no-referrer">\(refresh.map { "<meta http-equiv=\"refresh\" content=\"\($0);url=\(sealedPath)\">" } ?? "")
        <title>\(title)</title><style>\(css)</style>\(heading ? "<h1>\(title)</h1>" : "")\(body)</html>
        """
    }

    /// Icons, drawn once and used by name.
    static let symbols: String = {
        let paths: [(String, String)] = [
            ("left", "<path d='M15 5l-7 7 7 7'/>"), ("right", "<path d='M9 5l7 7-7 7'/>"), ("down", "<path d='M5 9l7 7 7-7'/>"),
            ("home", "<rect x='3' y='4' width='18' height='6' rx='2'/><rect x='3' y='14' width='18' height='6' rx='2'/>"),
            ("addon", "<path d='M9 3h6v4a2 2 0 104 0h2v8h-4a2 2 0 100 4v2H5v-6a2 2 0 100-4V7h4z'/>"),
            ("key", "<circle cx='8' cy='15' r='4.5'/><path d='M11.5 11.5L20 3M16 7l3 3'/>"),
            ("user", "<circle cx='12' cy='8' r='4'/><path d='M4 21c1-5 4-7 8-7s7 2 8 7'/>"),
            ("look", "<circle cx='12' cy='12' r='9'/><path d='M12 3a9 9 0 010 18z' fill='currentColor'/>"),
            ("save", "<path d='M12 3v11M8 10l4 4 4-4M4 16v4h16v-4'/>"),
            ("sliders", "<path d='M4 7h9M19 7h1M4 17h1M11 17h9'/><circle cx='16' cy='7' r='3'/><circle cx='8' cy='17' r='3'/>"),
            ("grip", "<path d='M5 8h14M5 12h14M5 16h14'/>"), ("dots", "<path d='M5 12h.01M12 12h.01M19 12h.01' stroke-width='3.4'/>"),
            ("top", "<path d='M5 4h14M12 20V9M7 13l5-5 5 5'/>"), ("bottom", "<path d='M5 20h14M12 4v11M7 11l5 5 5-5'/>"),
            ("up", "<path d='M12 20V5M6 11l6-6 6 6'/>"), ("downward", "<path d='M12 4v15M6 13l6 6 6-6'/>"),
            ("hide", "<path d='M3 12s3-6 9-6 9 6 9 6-3 6-9 6-9-6-9-6zM4 4l16 16'/>"),
            ("bin", "<path d='M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13'/>"),
        ]
        return "<svg hidden>" + paths.map { "<symbol id=\"i-\($0.0)\" viewBox=\"0 0 24 24\">\($0.1)</symbol>" }.joined() + "</svg>"
    }()

    static let css = """
    :root{color-scheme:dark;--bg:#000;--card:#161617;--up:#242426;--ink:#f2f1ec;--dim:#aeada8}
    *{box-sizing:border-box;min-width:0}[hidden]{display:none!important}
    html{background:var(--bg);overflow-x:clip;-webkit-text-size-adjust:100%}
    body{margin:0 auto;max-width:460px;min-height:100vh;overflow-x:clip;padding:20px 16px 32px;background:var(--bg);color:var(--ink);font:17px/1.4 -apple-system,system-ui,sans-serif;caret-color:var(--ink);-webkit-tap-highlight-color:transparent}
    ::selection{background:#f2f1ec;color:#111}::placeholder{color:#97968f;opacity:1}a{color:inherit;text-underline-offset:3px}
    :focus-visible{outline:3px solid var(--ink);outline-offset:3px}
    svg{width:28px;height:28px;flex:none;fill:none;stroke:currentColor;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}
    h1,h2{font-size:30px;line-height:1.1;letter-spacing:-.02em;margin:0}h1{margin-bottom:16px}h3{font-size:20px;margin:32px 0 10px}p{margin:0 0 14px}
    small{display:block;font-size:15px;font-weight:400;color:var(--dim);margin-top:2px}.hint{color:var(--dim)}
    .ok{border-radius:16px;background:#17241a;color:#cfe6d5;padding:14px 16px}
    #nv_fail,noscript .ok{background:#331d1b;color:#ffd5cf}
    label{display:block;margin:0 0 18px;font-weight:600}
    textarea,input{display:block;width:100%;min-height:58px;margin-top:8px;padding:16px;border-radius:16px;border:1.5px solid #38383b;background:var(--card);color:var(--ink);font:inherit;font-weight:400;resize:none}
    textarea{height:140px}
    button{font:inherit;color:inherit;cursor:pointer}
    .go{display:flex;align-items:center;justify-content:center;width:100%;min-height:60px;margin:0 0 12px;padding:8px 16px;border:0;border-radius:18px;background:var(--ink);color:#111;font-size:19px;font-weight:700;text-align:center;text-decoration:none;overflow-wrap:anywhere}
    .go:disabled{background:var(--up);color:#8f8e89;cursor:default}.go.quiet{background:var(--up);color:var(--ink)}
    .file{position:relative;cursor:pointer}.file input{position:absolute;inset:0;width:100%;height:100%;margin:0;opacity:0;cursor:pointer}.file:focus-within{outline:3px solid var(--ink);outline-offset:3px}
    .top{display:flex;justify-content:space-between;align-items:baseline;gap:12px;margin-bottom:16px}.top h1{margin:0}.top .hint{overflow-wrap:anywhere;text-align:right}
    #import{background:var(--ink);color:#111;border-radius:24px;padding:18px;margin-bottom:12px}#import label{font-size:20px;font-weight:700;margin-bottom:10px}
    #import textarea{height:88px;background:#fff;border-color:#b9b8b2;color:#111;caret-color:#111;font-size:17px}#import ::placeholder{color:#686762}
    #import .go{margin:0;background:#111;color:var(--ink)}#import .go:disabled{background:#d8d7d1;color:#5d5c58}#import :focus-visible{outline-color:#111}
    .tiles{display:grid;grid-template-columns:1fr 1fr;gap:12px}
    .tile{display:flex;flex-direction:column;justify-content:space-between;gap:14px;min-height:112px;padding:16px;border-radius:22px;background:var(--card);text-decoration:none;font-size:19px;font-weight:650;line-height:1.2;-webkit-hyphens:auto;hyphens:auto}
    .tile:active,summary:active,.bar a:active{background:var(--up)}
    .wide{grid-column:1/-1;flex-direction:row;align-items:center;justify-content:flex-start;min-height:84px}.wide svg:last-child{margin-left:auto;color:var(--dim)}
    .bar{display:flex;align-items:center;gap:8px;margin:-6px 0 16px -8px}.bar a{display:grid;place-items:center;width:52px;height:52px;flex:none;border-radius:50%}
    .group{border-radius:20px;background:var(--card);overflow:hidden;margin-bottom:12px}.group>*+*{border-top:1px solid #2a2a2c}.group input,.group textarea{background:var(--bg)}
    summary{list-style:none;cursor:pointer}summary::-webkit-details-marker{display:none}
    .group summary{display:flex;align-items:center;gap:12px;min-height:66px;padding:10px 16px;font-size:18px;font-weight:600;line-height:1.25}
    .group summary:focus-visible{outline-offset:-3px}.group summary svg{margin-left:auto;width:22px;color:var(--dim);transition:transform .2s}.group details[open]>summary svg{transform:rotate(180deg)}
    .in{padding:4px 16px 16px}.in .go{margin:0}.in>label:last-child{margin:0}
    ol,ul{list-style:none;margin:0;padding:0}.t{flex:1;padding:10px 0;font-size:18px;font-weight:600;line-height:1.25;overflow-wrap:anywhere}
    .rows{margin-bottom:20px}.rows li{display:flex;flex-wrap:wrap;align-items:center;min-height:72px;margin-bottom:8px;border-radius:18px;background:var(--card)}
    .rows li.drag{position:relative;z-index:2;background:#3a3a3d;box-shadow:0 10px 28px #000c}
    .grip{display:grid;place-items:center;width:60px;height:72px;flex:none;color:var(--dim);touch-action:none;user-select:none;-webkit-user-select:none;cursor:grab}
    .menu summary{display:grid;place-items:center;width:60px;height:72px;border-radius:18px}.menu[open]{width:100%;padding:0 12px 4px}.menu[open] summary{margin-left:auto}
    .more li{display:flex;align-items:center;gap:12px;min-height:66px;padding:8px 8px 8px 16px}.more button{min-height:48px;flex:none;padding:0 16px;border:0;border-radius:14px;background:var(--up);font-weight:600}
    .acts{display:grid;grid-template-columns:1fr 1fr;gap:10px;margin-bottom:10px}
    .acts button{display:flex;align-items:center;gap:12px;min-height:62px;padding:0 16px;border:0;border-radius:16px;background:#2c2c2f;font-weight:600;line-height:1.2;text-align:left}
    .acts button:disabled{color:#85847f}.acts [value^=hide],.acts [value^=delete]{grid-column:1/-1}.acts [value^=delete]{color:#ff8a80}
    dialog{width:100%;max-width:460px;margin:auto auto 0;padding:20px 16px 22px;border:0;border-radius:26px 26px 0 0;background:#1c1c1e;color:var(--ink)}
    dialog::backdrop{background:#000a}dialog h3{margin:0 0 14px;font-size:21px;line-height:1.25;overflow-wrap:anywhere}dialog .go{margin:0}
    dialog[open]{animation:up .24s cubic-bezier(.2,.8,.2,1)}@keyframes up{from{transform:translateY(60px)}}
    #toast{position:fixed;z-index:9;left:50%;top:14px;width:calc(100% - 32px);max-width:428px;padding:15px 18px;border-radius:18px;background:#cfe6d5;color:#10200f;font-weight:600;visibility:hidden;transform:translate(-50%,-90px);transition:transform .28s cubic-bezier(.2,.8,.2,1),visibility .28s}
    #toast.on{visibility:visible;transform:translate(-50%,0)}.busy{pointer-events:none;opacity:.6}
    .view+.view{margin-top:44px}.send{margin-top:18px}
    .js .view{display:none;margin:0}.js .view.on{display:block;animation:in .2s cubic-bezier(.2,.8,.2,1)}.js .view:not(#start){padding-bottom:88px}@keyframes in{from{transform:translateX(14px);opacity:.4}}
    .js .send{position:fixed;z-index:3;bottom:0;left:50%;width:100%;max-width:460px;margin:0 0 0 max(-50vw,-230px);padding:14px 16px 4px;background:linear-gradient(#0000,#000 26%)}
    @media(prefers-reduced-motion:reduce){*{animation:none!important;transition:none!important}}
    """
}
