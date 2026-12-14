// Lyx input dialog for macOS (JXA / Cocoa): native text fields, so Chinese IME candidates show.
// Drawn in the current Lyx theme, resizable in width, Tab moves between fields.
// Used by FUN.GetUserInputs in _Lyx_HOME.lua (pattern from ReaLive tools/notes_dialog.js).
// usage: osascript -l JavaScript lyx_input_dialog.js <in.json> <out.txt> [--dry]
//   in.json: { title, captions[], values[], bg, text, accent, frame, button, font, font_px,
//              r_frame, r_button, spacing, extra_w, saved: "x y w" | "" }
//   out.txt: line 1 "OK" | "CANCEL", line 2 window "x y w", line 3 values joined by \x1E
ObjC.import('Cocoa');

const OK = 1000, CANCEL = 1001;

ObjC.registerSubclass({
  name: 'LyxInputCtl',
  methods: {
    'ok:':     { types: ['void', ['id']], implementation: function (s) { $.NSApp.stopModalWithCode(OK); } },
    'cancel:': { types: ['void', ['id']], implementation: function (s) { $.NSApp.stopModalWithCode(CANCEL); } },
    'windowShouldClose:': { types: ['bool', ['id']], implementation: function (w) { $.NSApp.stopModalWithCode(CANCEL); return false; } },
  },
});

function col(hex) {
  return $.NSColor.colorWithSRGBRedGreenBlueAlpha(((hex >> 16) & 255) / 255, ((hex >> 8) & 255) / 255, (hex & 255) / 255, 1);
}
function lum(hex) { return (0.299 * ((hex >> 16) & 255) + 0.587 * ((hex >> 8) & 255) + 0.114 * (hex & 255)) / 255; }

function run(argv) {
  const inPath = argv[0], outPath = argv[1], dry = argv[2] === '--dry';
  const cfg = JSON.parse(ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(inPath, $.NSUTF8StringEncoding, null)));
  const n = cfg.captions.length;
  const fpx = cfg.font_px || 14;
  const s = fpx / 14;  // layout scale follows the font size
  const P = Math.round(14 * s), GAPX = Math.round(12 * s), GAPY = Math.round((cfg.spacing || 8) * s);
  const ROW = Math.round(fpx * 2), BTN_H = Math.round(fpx * 2), BTN_W = Math.round(80 * s);

  // theme font "" = PingFang, like the ImGui GUIs (_Lyx_GUI)
  let font = $.NSFont.fontWithNameSize(cfg.font || 'PingFangTC-Regular', fpx);
  if (!font || font.isNil()) font = $.NSFont.systemFontOfSize(fpx);

  const app = $.NSApplication.sharedApplication;
  app.setActivationPolicy(1);  // accessory: no Dock icon

  // label column = longest caption
  const labels = cfg.captions.map(c => {
    const l = $.NSTextField.labelWithString($(c));
    l.font = font;
    l.textColor = col(cfg.text);
    l.sizeToFit;
    return l;
  });
  const labelW = Math.max(1, ...labels.map(l => l.frame.size.width));
  const fieldW = Math.round((240 + (cfg.extra_w || 0) / 2) * s);
  const W = P + labelW + GAPX + fieldW + P;
  const H = P + n * ROW + (n - 1) * GAPY + Math.round(GAPY * 1.6) + BTN_H + P;

  const mask = 1 | 2 | 8;  // titled | closable | resizable
  const win = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDefer($.NSMakeRect(0, 0, W, H), mask, 2, false);
  win.title = $(cfg.title || 'Lyx');
  win.titlebarAppearsTransparent = true;
  win.backgroundColor = col(cfg.bg);
  win.appearance = $.NSAppearance.appearanceNamed(lum(cfg.bg) < 0.5 ? $.NSAppearanceNameDarkAqua : $.NSAppearanceNameAqua);
  win.level = 3;  // floating above REAPER
  win.releasedWhenClosed = false;
  win.contentMinSize = $.NSMakeSize(P + labelW + GAPX + 120 * s + P, H);
  win.contentMaxSize = $.NSMakeSize(100000, H);  // width only
  const ctl = $.LyxInputCtl.alloc.init;
  win.delegate = ctl;
  const view = win.contentView;

  // rounded fill (NSBox custom: JXA can't hand CGColor to a layer)
  function rounded(frame, color, r, mask) {
    const b = $.NSBox.alloc.initWithFrame(frame);
    b.boxType = 4;  // custom
    b.titlePosition = 0;
    b.borderWidth = 0;
    b.fillColor = col(color);
    b.cornerRadius = r;
    b.contentViewMargins = $.NSMakeSize(0, 0);
    b.autoresizingMask = mask;
    view.addSubview(b);
    return b;
  }

  const fields = [];
  for (let i = 0; i < n; i++) {
    const top = H - P - i * (ROW + GAPY);  // top edge of row i
    const lab = labels[i];
    const lh = lab.frame.size.height;
    lab.frame = $.NSMakeRect(P, top - ROW + (ROW - lh) / 2, labelW, lh);
    lab.autoresizingMask = 8;  // stay at top
    view.addSubview(lab);

    const box = rounded($.NSMakeRect(P + labelW + GAPX, top - ROW, fieldW, ROW), cfg.frame, (cfg.r_frame || 6) * s, 2 | 8);  // grow in width, stay at top

    const tf = $.NSTextField.alloc.initWithFrame($.NSMakeRect(0, 0, 10, 10));
    tf.bezeled = false; tf.bordered = false; tf.drawsBackground = false;
    tf.focusRingType = 1;  // none: the box is the field
    tf.font = font;
    tf.textColor = col(cfg.text);
    tf.usesSingleLineMode = true;
    tf.cell.scrollable = true;
    tf.cell.wraps = false;
    tf.stringValue = $(cfg.values[i] || '');
    tf.sizeToFit;
    const th = tf.frame.size.height;
    const inset = Math.round(7 * s);
    tf.frame = $.NSMakeRect(inset, (ROW - th) / 2, fieldW - inset * 2, th);
    tf.autoresizingMask = 2;
    box.contentView.addSubview(tf);
    fields.push(tf);
  }
  for (let i = 0; i < n; i++) fields[i].nextKeyView = fields[(i + 1) % n];  // Tab wraps

  function button(title, x, bgc, fgc, key, sel) {
    rounded($.NSMakeRect(x, P, BTN_W, BTN_H), bgc, (cfg.r_button || 6) * s, 32);
    const b = $.NSButton.alloc.initWithFrame($.NSMakeRect(x, P, BTN_W, BTN_H));
    b.bordered = false;
    b.title = $(title);
    b.font = font;
    b.contentTintColor = col(fgc);  // title colour of a borderless button
    b.keyEquivalent = $(key);
    b.target = ctl;
    b.action = sel;
    b.autoresizingMask = 32;  // stay at bottom
    view.addSubview(b);
  }
  button('OK', P, cfg.accent, cfg.bg, '\r', 'ok:');
  button('Cancel', P + BTN_W + Math.round(8 * s), cfg.button, cfg.text, '\x1b', 'cancel:');

  // remembered spot (x, top y, width) if still on a screen, else centred
  const sv = (cfg.saved || '').split(' ').map(Number);
  let placed = false;
  if (sv.length === 3 && sv.every(isFinite)) {
    const fr = win.frame;
    const w = Math.max(sv[2], fr.size.width);
    const rect = $.NSMakeRect(sv[0], sv[1] - fr.size.height, w, fr.size.height);
    const screens = $.NSScreen.screens;
    for (let i = 0; i < screens.count; i++) {
      const f = screens.objectAtIndex(i).frame;
      if (sv[0] + 40 > f.origin.x && sv[0] + 40 < f.origin.x + f.size.width &&
          sv[1] - 10 > f.origin.y && sv[1] - 10 <= f.origin.y + f.size.height) { placed = true; break; }
    }
    if (placed) win.setFrameDisplay(rect, false);
  }
  if (!placed) win.center;

  win.initialFirstResponder = fields[0];
  if (argv[2] === '--png') {  // dev: render the window to argv[3] without showing it
    const fv = view.superview, rep = fv.bitmapImageRepForCachingDisplayInRect(fv.bounds);
    fv.cacheDisplayInRectToBitmapImageRep(fv.bounds, rep);
    rep.representationUsingTypeProperties(4, $({})).writeToFileAtomically($(argv[3]), true);
    return 'png';
  }
  if (dry) return 'ok ' + W + 'x' + H;

  app.activateIgnoringOtherApps(true);
  win.makeKeyAndOrderFront(null);
  win.makeFirstResponder(fields[0]);
  const r = app.runModalForWindow(win);
  const fr = win.frame;
  win.orderOut(null);

  const ok = Number(r) === OK;
  const vals = fields.map(f => ObjC.unwrap(f.stringValue)).join('\x1E');
  const pos = Math.round(fr.origin.x) + ' ' + Math.round(fr.origin.y + fr.size.height) + ' ' + Math.round(fr.size.width);
  $((ok ? 'OK' : 'CANCEL') + '\n' + pos + '\n' + (ok ? vals : ''))
    .writeToFileAtomicallyEncodingError($(outPath), true, $.NSUTF8StringEncoding, null);

  const reaper = $.NSRunningApplication.runningApplicationsWithBundleIdentifier($('com.cockos.reaper'));
  if (reaper.count > 0) reaper.objectAtIndex(0).activateWithOptions(2);  // focus back to REAPER
}
