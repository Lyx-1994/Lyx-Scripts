// ReaLive Notes 內嵌式編輯框（JXA / Cocoa 原生 NSTextView）
// 蓋在 Notes 面板正上方、同大小，看起來像直接在面板裡打字；原生文字框 → 中文輸入法選字正常
// Return = 換行，⌘Return = 存檔，Esc = 取消，點框外（失焦）= 存檔
// 用法: osascript -l JavaScript notes_dialog.js <in.txt> <out.txt> <x> <y> <w> <h> <font_px> [<bg_rgba> <fg_rgba>] [--line] [--dry]
//   --line = 單行框（表格儲存格）：無邊框、Return 存檔
//   x,y = 面板左下角的 macOS 原生座標（ImGui.PointConvertNative 轉過）
// 取消時 out 寫入 "__RLCXL__"
ObjC.import('Cocoa');

const OK = 1000, CANCEL = 1001, RET = 1002, TAB = 1003;
// 存檔時在文字最後附上是怎麼結束的 -- saved text ends with how the edit ended
const HOW = { 1000: '', 1002: '\x1eret', 1003: '\x1etab' };

ObjC.registerSubclass({
  name: 'RLNotesCtl',
  methods: {
    'ok:':     { types: ['void', ['id']], implementation: function (s) { $.NSApp.stopModalWithCode(OK); } },
    'ret:':    { types: ['void', ['id']], implementation: function (s) { $.NSApp.stopModalWithCode(RET); } },
    // 單行框的 Tab：存檔並跳下一格 -- Tab in a one-line field: save and go to the next one
    'control:textView:doCommandBySelector:': { types: ['char', ['id', 'id', 'selector']], implementation: function (c, tv, sel) {
      if (String(sel) !== 'insertTab:') return false;
      $.NSApp.stopModalWithCode(TAB); return true;
    } },
    'cancel:': { types: ['void', ['id']], implementation: function (s) { $.NSApp.stopModalWithCode(CANCEL); } },
    // 失焦（點框外 / 切到別的 app）→ 存檔 -- losing focus saves
    'windowDidResignKey:': { types: ['void', ['id']], implementation: function (n) { $.NSApp.stopModalWithCode(OK); } },
  },
});

// 無邊框視窗預設不能接收鍵盤，子類別打開 -- borderless windows can't become key by default
ObjC.registerSubclass({
  name: 'RLKeyWin',
  superclass: 'NSWindow',
  methods: { 'canBecomeKeyWindow': { types: ['char', []], implementation: function () { return true; } } },
});

// 0xRRGGBBAA（ImGui 色值）→ NSColor
function rgba(v, fr, fg, fb) {
  if (!(v >= 0)) return rgb(fr, fg, fb);
  return rgb((v >>> 24) & 255, (v >>> 16) & 255, (v >>> 8) & 255);
}

function rgb(r, g, b) { return $.NSColor.colorWithSRGBRedGreenBlueAlpha(r / 255, g / 255, b / 255, 1); }

function run(argv) {
  const inPath = argv[0], outPath = argv[1];
  const x = +argv[2] || 200, y = +argv[3] || 200;
  const flags = argv.slice(7);
  const line = flags.indexOf('--line') >= 0, dry = flags.indexOf('--dry') >= 0;
  const W = line ? Math.max(+argv[4] || 160, 40) : Math.max(+argv[4] || 300, 160);
  const H = line ? Math.max(+argv[5] || 20, 12) : Math.max(+argv[5] || 200, 56);
  const fpx = +argv[6] || 13;
  const bg = rgba(argv[7] && argv[7][0] !== '-' ? +argv[7] : NaN, 22, 22, 26);
  const fg = rgba(argv[8] && argv[8][0] !== '-' ? +argv[8] : NaN, 225, 225, 230);

  const app = $.NSApplication.sharedApplication;
  app.setActivationPolicy(1);  // Accessory：不出現在 Dock
  let def = $.NSString.stringWithContentsOfFileEncodingError(inPath, $.NSUTF8StringEncoding, null);
  if (def.isNil()) def = $('');

  if (line) return runLine(app, def, x, y, W, H, fpx, bg, fg, outPath, dry);

  // 有標題列樣式才能接收鍵盤，但把標題列藏起來、內容延伸滿版 -- titled (so it can be key) but titlebar hidden
  const mask = 1 | (1 << 15);  // Titled | FullSizeContentView
  const win = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDefer($.NSMakeRect(x, y, W, H), mask, 2, false);
  win.titlebarAppearsTransparent = true;
  win.titleVisibility = 1;  // hidden
  for (let i = 0; i < 3; i++) { const b = win.standardWindowButton(i); if (!b.isNil()) b.hidden = true; }
  win.movable = false;
  win.level = 3;  // floating：蓋在 REAPER 上面
  win.backgroundColor = bg;
  win.releasedWhenClosed = false;

  const ctl = $.RLNotesCtl.alloc.init;
  win.delegate = ctl;

  const hint_h = Math.round(fpx * 1.5);
  const sv = $.NSScrollView.alloc.initWithFrame($.NSMakeRect(0, hint_h, W, H - hint_h));
  sv.hasVerticalScroller = true;
  sv.autohidesScrollers = true;
  sv.drawsBackground = false;
  sv.autoresizingMask = 2 | 16;
  const tv = $.NSTextView.alloc.initWithFrame($.NSMakeRect(0, 0, W, H - hint_h));
  tv.minSize = $.NSMakeSize(0, H - hint_h);
  tv.maxSize = $.NSMakeSize(1e7, 1e7);
  tv.verticallyResizable = true;
  tv.horizontallyResizable = false;
  tv.autoresizingMask = 2;
  tv.textContainer.widthTracksTextView = true;
  tv.richText = false;
  tv.allowsUndo = true;
  tv.automaticQuoteSubstitutionEnabled = false;
  tv.automaticDashSubstitutionEnabled = false;
  tv.font = $.NSFont.systemFontOfSize(fpx);
  tv.textColor = fg;
  tv.insertionPointColor = rgb(255, 255, 255);
  tv.drawsBackground = false;
  tv.textContainerInset = $.NSMakeSize(6, 6);
  tv.string = def;
  tv.setSelectedRange($.NSMakeRange(def.length, 0));  // 游標放文末 -- caret at end
  sv.documentView = tv;
  win.contentView.addSubview(sv);

  // 底部提示 -- hint line
  const hint = $.NSTextField.labelWithString($('⌘↩ Save    Esc Cancel'));
  hint.font = $.NSFont.systemFontOfSize(Math.max(9, fpx - 3));
  hint.textColor = rgb(110, 110, 120);
  hint.alignment = 1;  // right
  hint.frame = $.NSMakeRect(6, 2, W - 12, hint_h - 2);
  win.contentView.addSubview(hint);

  // 隱形按鈕綁快捷鍵 -- invisible buttons carry the shortcuts
  function keyBtn(key, mod, sel) {
    const b = $.NSButton.alloc.initWithFrame($.NSMakeRect(-100, -100, 1, 1));
    b.keyEquivalent = $(key);
    b.keyEquivalentModifierMask = mod;
    b.target = ctl;
    b.action = sel;
    win.contentView.addSubview(b);
  }
  keyBtn('\r', 1 << 20, 'ret:');     // ⌘Return
  keyBtn('\x1b', 0, 'cancel:');      // Esc

  win.initialFirstResponder = tv;
  if (dry) return 'ok';

  app.activateIgnoringOtherApps(true);
  win.makeKeyAndOrderFront(null);
  win.makeFirstResponder(tv);
  const r = app.runModalForWindow(win);
  win.delegate = null;
  win.orderOut(null);
  const out = Number(r) in HOW ? $(ObjC.unwrap(tv.string) + HOW[Number(r)]) : $('__RLCXL__');  // JXA 回傳的是字串 "1000" -- JXA returns a string
  out.writeToFileAtomicallyEncodingError($(outPath), true, $.NSUTF8StringEncoding, null);
}

// 單行框：無邊框、無陰影，剛好蓋住表格那一格 -- one-line field: borderless, shadowless, exactly over the table cell
function runLine(app, def, x, y, W, H, fpx, bg, fg, outPath, dry) {
  const win = $.RLKeyWin.alloc.initWithContentRectStyleMaskBackingDefer($.NSMakeRect(x, y, W, H), 0, 2, false);
  win.hasShadow = false;
  win.level = 3;
  win.backgroundColor = bg;
  win.releasedWhenClosed = false;
  const ctl = $.RLNotesCtl.alloc.init;
  win.delegate = ctl;

  const font = $.NSFont.systemFontOfSize(fpx);
  const lh = Math.ceil(font.ascender - font.descender + font.leading) + 2;
  const tf = $.NSTextField.alloc.initWithFrame($.NSMakeRect(2, Math.round((H - lh) / 2), W - 4, lh));
  tf.bezeled = false;
  tf.bordered = false;
  tf.drawsBackground = false;
  tf.focusRingType = 1;  // none
  tf.editable = true;
  tf.font = font;
  tf.textColor = fg;
  tf.cell.usesSingleLineMode = true;
  tf.cell.wraps = false;
  tf.cell.scrollable = true;
  tf.stringValue = def;
  tf.target = ctl;
  tf.delegate = ctl;
  tf.cell.sendsActionOnEndEditing = false;
  tf.action = 'ret:';   // Return（輸入法選字中的 Return 不會觸發）-- Return; not fired while the IME is composing
  win.contentView.addSubview(tf);

  const esc = $.NSButton.alloc.initWithFrame($.NSMakeRect(-100, -100, 1, 1));
  esc.keyEquivalent = $('\x1b');
  esc.target = ctl;
  esc.action = 'cancel:';
  win.contentView.addSubview(esc);

  if (dry) return 'ok';
  app.activateIgnoringOtherApps(true);
  win.makeKeyAndOrderFront(null);
  win.makeFirstResponder(tf);  // 全選，跟原本的儲存格編輯一樣 -- selects all, like the old cell edit
  const r = app.runModalForWindow(win);
  win.delegate = null;
  win.orderOut(null);
  const out = Number(r) in HOW ? $(ObjC.unwrap(tf.stringValue) + HOW[Number(r)]) : $('__RLCXL__');
  out.writeToFileAtomicallyEncodingError($(outPath), true, $.NSUTF8StringEncoding, null);
}
