# Phone page: overview and short views

**Why.** The page behind the QR code was one long form with seven sections: small controls (38 px buttons, six per
row of „Startseite ordnen“), four fields for things the app can tell apart by itself, and the backup at the very end.

**What.** An overview (import field, tiles) and one short view per section. Approved as a clickable draft on 2026-12-29.

**Approaches.** (1) Overview plus views: least scrolling, one more tap. Chosen. (2) One page with folded sections: gets
long again when opened. (3) Tab bar: seven sections do not fit four tabs.

**Decisions**
- One document, one form. The URL fragment picks the view, so the anchors of the QR codes keep working and text typed in
  one view survives a change to another. The send button counts what is filled in; tiles mark unsent input.
- Without the script every section is shown one below the other (the sealed Nuvio sign-in needs the script, as before).
- „Sicherung“ is a section of its own (`#sicherung`).
- `row_import` replaces the fields for collection link, collection code and list. The former field names are still
  accepted by `POST /submit`. The Fusion kit keeps its field: its link cannot be told from a collection link.
- Rows: drag handle and one menu per row (sheet). Deleting asks inside the sheet.
- Controls are at least 44 px high, text at least 15 px, inputs 17 px (iOS does not zoom in).
- No paste button: browsers allow reading the clipboard only on secure origins, the page is plain HTTP.

**Unchanged.** Session, single-use token, confirmation on the TV, sealed sign-in, no stored value on the page.
