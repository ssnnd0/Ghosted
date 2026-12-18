//! The window. Dark, one column, two sections (Install, Pairing). The run happens on its own
//! thread and talks to this through `Shared`; this file only draws and answers its questions.

use eframe::egui::{
    self, Align, Align2, Button, Color32, CornerRadius, FontFamily, FontId, Frame, Layout, Rect, RichText, Sense,
    Stroke, TextEdit, Ui, pos2, vec2,
};
use std::{
    io::Write,
    sync::{
        Arc, Mutex, mpsc,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

use crate::{
    device,
    io::{Ask, Io, Mode, Reply, StepStatus},
    pipeline, rename, state,
};

const BG: Color32 = Color32::from_rgb(0x0A, 0x0D, 0x13);
const CARD: Color32 = Color32::from_rgb(0x13, 0x18, 0x21);
const CARD_HI: Color32 = Color32::from_rgb(0x1A, 0x20, 0x2B);
const LINE: Color32 = Color32::from_rgb(0x24, 0x2B, 0x38);
const TEXT: Color32 = Color32::from_rgb(0xEC, 0xEF, 0xF5);
const MUTED: Color32 = Color32::from_rgb(0x8B, 0x95, 0xA7);
const ACCENT: Color32 = Color32::from_rgb(0x0A, 0x84, 0xFF);
const ACCENT_SOFT: Color32 = Color32::from_rgb(0x12, 0x2B, 0x4D);
const GREEN: Color32 = Color32::from_rgb(0x30, 0xD1, 0x58);
const AMBER: Color32 = Color32::from_rgb(0xFF, 0xB5, 0x34);
const RED: Color32 = Color32::from_rgb(0xFF, 0x45, 0x3A);

/// Set when a bold Segoe UI could be loaded; otherwise "bold" text just uses the normal font.
static HAVE_BOLD: AtomicBool = AtomicBool::new(false);

#[derive(Clone, Copy, PartialEq)]
enum Tab {
    Install,
    Pairing,
}

#[derive(Clone, PartialEq)]
enum Phone {
    Checking,
    NoService,
    NoPhone,
    Connected(String),
}

struct Shared {
    mode: Mode,
    steps: Vec<(StepStatus, String)>,
    log: Vec<String>,
    progress: Option<f32>,
    ask: Option<(Ask, mpsc::Sender<Reply>)>,
    running: bool,
    outcome: Option<Result<(), String>>,
    phone: Phone,
}

fn fresh_steps() -> Vec<(StepStatus, String)> {
    vec![(StepStatus::Pending, String::new()); 3]
}

struct GuiIo {
    shared: Arc<Mutex<Shared>>,
    ctx: egui::Context,
}

impl GuiIo {
    fn lock(&self) -> std::sync::MutexGuard<'_, Shared> {
        self.shared.lock().unwrap_or_else(|p| p.into_inner())
    }
}

impl Io for GuiIo {
    fn say(&self, msg: &str) {
        if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(state::dir().join("setup.log")) {
            let _ = writeln!(f, "{msg}");
        }
        self.lock().log.push(msg.to_string());
        self.ctx.request_repaint();
    }

    fn step(&self, idx: usize, status: StepStatus, detail: &str) {
        if status == StepStatus::Failed {
            let title = self.lock().mode.steps().get(idx).copied().unwrap_or("Step");
            self.say(&format!("{title}: {detail}"));
        }
        if let Some(s) = self.lock().steps.get_mut(idx) {
            *s = (status, detail.lines().next().unwrap_or("").to_string());
        }
        self.ctx.request_repaint();
    }

    fn progress(&self, frac: Option<f32>) {
        self.lock().progress = frac;
        self.ctx.request_repaint();
    }

    fn ask(&self, ask: Ask) -> Reply {
        let (tx, rx) = mpsc::channel();
        self.lock().ask = Some((ask, tx));
        self.ctx.request_repaint();
        // The window closing drops the sender, which reads as cancelling.
        rx.recv().unwrap_or(Reply::Cancel)
    }
}

pub struct App {
    shared: Arc<Mutex<Shared>>,
    ctx: egui::Context,
    tab: Tab,
    apple_id: String,
    password: String,
    app_name: String,
    code: String,
    show_details: bool,
}

impl App {
    pub fn new(cc: &eframe::CreationContext<'_>) -> Self {
        let ctx = cc.egui_ctx.clone();
        fonts(&ctx);
        style(&ctx);
        let shared = Arc::new(Mutex::new(Shared {
            mode: Mode::Install,
            steps: fresh_steps(),
            log: Vec::new(),
            progress: None,
            ask: None,
            running: false,
            outcome: None,
            phone: Phone::Checking,
        }));
        spawn_phone_watcher(shared.clone(), ctx.clone());
        App {
            shared,
            ctx,
            tab: Tab::Install,
            apple_id: state::load().apple_id.unwrap_or_default(),
            password: String::new(),
            app_name: state::load().app_name.unwrap_or_default(),
            code: String::new(),
            show_details: false,
        }
    }

    fn start(&mut self, mode: Mode) {
        {
            let mut s = self.shared.lock().unwrap_or_else(|p| p.into_inner());
            if s.running {
                return;
            }
            s.mode = mode;
            s.steps = fresh_steps();
            s.log.clear();
            s.progress = None;
            s.outcome = None;
            s.running = true;
        }
        io_mark_run();
        let io = Arc::new(GuiIo { shared: self.shared.clone(), ctx: self.ctx.clone() });
        let shared = self.shared.clone();
        let ctx = self.ctx.clone();
        std::thread::spawn(move || {
            // A panic must end the run visibly, not leave the window on "Working…" forever.
            let work = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                match tokio::runtime::Builder::new_multi_thread().enable_all().build() {
                    Ok(rt) => rt.block_on(pipeline::run(io.clone(), mode)).map_err(|e| format!("{e:#}")),
                    Err(e) => Err(e.to_string()),
                }
            }));
            let outcome = work.unwrap_or_else(|p| {
                let what = p
                    .downcast_ref::<&str>()
                    .map(|s| s.to_string())
                    .or_else(|| p.downcast_ref::<String>().cloned())
                    .unwrap_or_default();
                Err(format!("The app hit an internal error ({what}). The details log has more."))
            });
            // The step that was mid-flight never got to report; show it as failed.
            for step in shared.lock().unwrap_or_else(|p| p.into_inner()).steps.iter_mut() {
                if step.0 == StepStatus::Running {
                    step.0 = StepStatus::Failed;
                }
            }
            if let Err(e) = &outcome {
                io.say(&format!("Failed: {e}"));
            }
            let mut s = shared.lock().unwrap_or_else(|p| p.into_inner());
            s.running = false;
            s.progress = None;
            s.outcome = Some(outcome);
            drop(s);
            ctx.request_repaint();
        });
    }
}

/// Separates runs in the log file; the log is never truncated, so older runs stay readable.
fn io_mark_run() {
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(state::dir().join("setup.log")) {
        let _ = writeln!(f, "\n=== run {} ===", state::now());
    }
}

/// Looks for the phone every couple of seconds while no run is going.
fn spawn_phone_watcher(shared: Arc<Mutex<Shared>>, ctx: egui::Context) {
    std::thread::spawn(move || {
        let Ok(rt) = tokio::runtime::Builder::new_current_thread().enable_all().build() else { return };
        loop {
            let running = shared.lock().map(|s| s.running).unwrap_or(false);
            if !running {
                let found = match rt.block_on(device::find_phone()) {
                    Ok(p) => Phone::Connected(p.device.udid.clone()),
                    Err(e) if e.to_string().contains("Apple Mobile Device Service") => Phone::NoService,
                    Err(_) => Phone::NoPhone,
                };
                if let Ok(mut s) = shared.lock() {
                    if s.phone != found {
                        s.phone = found;
                        ctx.request_repaint();
                    }
                }
            }
            std::thread::sleep(Duration::from_secs(2));
        }
    });
}

/// The system UI font looks native: Segoe UI on Windows, Arial on macOS, DejaVu Sans on Linux.
/// egui's built-in font is the fallback when none of them can be read.
#[cfg(windows)]
const PLATFORM: &str = "Windows";
#[cfg(target_os = "macos")]
const PLATFORM: &str = "Mac";
#[cfg(not(any(windows, target_os = "macos")))]
const PLATFORM: &str = "Linux";

#[cfg(windows)]
const OPEN_CMD: &str = "explorer";
#[cfg(target_os = "macos")]
const OPEN_CMD: &str = "open";
#[cfg(not(any(windows, target_os = "macos")))]
const OPEN_CMD: &str = "xdg-open";

#[cfg(windows)]
const NO_SERVICE_HINT: &str = "Install iTunes or Apple Devices from the Microsoft Store, open it once, then come back.";
#[cfg(target_os = "macos")]
const NO_SERVICE_HINT: &str = "The Mac's USB service isn't answering. Unplug and replug the iPhone, then come back.";
#[cfg(not(any(windows, target_os = "macos")))]
const NO_SERVICE_HINT: &str = "Install usbmuxd (sudo apt install usbmuxd, or your distro's package), start it, then come back.";

fn fonts(ctx: &egui::Context) {
    #[cfg(windows)]
    const REGULAR: &[&str] = &[r"C:\Windows\Fonts\segoeui.ttf"];
    #[cfg(windows)]
    const BOLD: &[&str] = &[r"C:\Windows\Fonts\segoeuib.ttf"];
    #[cfg(target_os = "macos")]
    const REGULAR: &[&str] = &["/System/Library/Fonts/Supplemental/Arial.ttf", "/Library/Fonts/Arial.ttf"];
    #[cfg(target_os = "macos")]
    const BOLD: &[&str] = &["/System/Library/Fonts/Supplemental/Arial Bold.ttf", "/Library/Fonts/Arial Bold.ttf"];
    #[cfg(not(any(windows, target_os = "macos")))]
    const REGULAR: &[&str] = &[
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/TTF/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf",
    ];
    #[cfg(not(any(windows, target_os = "macos")))]
    const BOLD: &[&str] = &[
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
        "/usr/share/fonts/dejavu/DejaVuSans-Bold.ttf",
        "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf",
        "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf",
    ];
    let first = |paths: &[&str]| paths.iter().find_map(|p| std::fs::read(p).ok());

    let mut defs = egui::FontDefinitions::default();
    if let Some(bytes) = first(REGULAR) {
        defs.font_data.insert("system".into(), Arc::new(egui::FontData::from_owned(bytes)));
        if let Some(f) = defs.families.get_mut(&FontFamily::Proportional) {
            f.insert(0, "system".into());
        }
    }
    if let Some(bytes) = first(BOLD) {
        defs.font_data.insert("system-bold".into(), Arc::new(egui::FontData::from_owned(bytes)));
        defs.families.insert(FontFamily::Name("bold".into()), vec!["system-bold".into()]);
        HAVE_BOLD.store(true, Ordering::Relaxed);
    }
    ctx.set_fonts(defs);
}

fn style(ctx: &egui::Context) {
    ctx.set_theme(egui::Theme::Dark);
    ctx.all_styles_mut(|style| {
        use egui::TextStyle;
        let f = |s: f32| FontId::new(s, FontFamily::Proportional);
        style.text_styles.insert(TextStyle::Heading, f(26.0));
        style.text_styles.insert(TextStyle::Body, f(15.0));
        style.text_styles.insert(TextStyle::Button, f(15.0));
        style.text_styles.insert(TextStyle::Small, f(12.5));
        style.spacing.item_spacing = vec2(10.0, 10.0);
        style.spacing.button_padding = vec2(16.0, 9.0);
        style.spacing.interact_size.y = 34.0;
        style.spacing.text_edit_width = 280.0;
        let v = &mut style.visuals;
        v.panel_fill = BG;
        v.window_fill = BG;
        v.extreme_bg_color = Color32::from_rgb(0x0E, 0x12, 0x19);
        v.override_text_color = Some(TEXT);
        v.selection.bg_fill = ACCENT.gamma_multiply(0.45);
        v.selection.stroke = Stroke::new(1.0, ACCENT);
        v.widgets.noninteractive.bg_stroke = Stroke::new(1.0, LINE);
        for w in [&mut v.widgets.inactive, &mut v.widgets.hovered, &mut v.widgets.active] {
            w.corner_radius = CornerRadius::same(10);
        }
        v.widgets.inactive.bg_fill = CARD_HI;
        v.widgets.inactive.weak_bg_fill = CARD_HI;
        v.widgets.inactive.bg_stroke = Stroke::new(1.0, LINE);
        v.widgets.hovered.weak_bg_fill = Color32::from_rgb(0x24, 0x2B, 0x38);
        v.widgets.hovered.bg_stroke = Stroke::new(1.0, MUTED);
        v.widgets.active.weak_bg_fill = Color32::from_rgb(0x2C, 0x34, 0x44);
    });
}

fn bold(text: impl Into<String>, size: f32) -> RichText {
    let t = RichText::new(text.into()).size(size);
    if HAVE_BOLD.load(Ordering::Relaxed) { t.family(FontFamily::Name("bold".into())) } else { t.strong() }
}

fn muted(text: impl Into<String>) -> RichText {
    RichText::new(text.into()).color(MUTED).size(13.5)
}

fn card(ui: &mut Ui, add: impl FnOnce(&mut Ui)) {
    Frame::new()
        .fill(CARD)
        .stroke(Stroke::new(1.0, LINE))
        .corner_radius(16)
        .inner_margin(18)
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            add(ui);
        });
}

fn primary(text: &str) -> Button<'static> {
    Button::new(RichText::new(text).size(16.0).color(Color32::WHITE))
        .fill(ACCENT)
        .stroke(Stroke::NONE)
        .corner_radius(12)
        .min_size(vec2(0.0, 46.0))
}

fn secondary(text: &str) -> Button<'static> {
    Button::new(RichText::new(text).size(15.0)).corner_radius(12).min_size(vec2(0.0, 44.0))
}

/// The app's mark: a ghost on an accent tile.
fn logo(ui: &mut Ui, size: f32) {
    let (rect, _) = ui.allocate_exact_size(vec2(size, size), Sense::hover());
    let p = ui.painter();
    p.rect_filled(rect, (size * 0.28) as u8, ACCENT);
    let c = rect.center();
    let r = size * 0.24;
    let body = Color32::WHITE;
    p.circle_filled(pos2(c.x, c.y - r * 0.25), r, body);
    p.rect_filled(Rect::from_min_max(pos2(c.x - r, c.y - r * 0.25), pos2(c.x + r, c.y + r * 0.95)), 0, body);
    for i in 0..3 {
        let x = c.x - r + r * (2.0 / 3.0) * (i as f32 + 0.5);
        p.circle_filled(pos2(x, c.y + r * 0.95 + 0.5), r / 3.0, ACCENT);
    }
    for dx in [-0.38, 0.38] {
        p.circle_filled(pos2(c.x + r * dx, c.y - r * 0.3), r * 0.12, ACCENT);
    }
}

fn dot(ui: &mut Ui, color: Color32) {
    let (rect, _) = ui.allocate_exact_size(vec2(10.0, 10.0), Sense::hover());
    ui.painter().circle_filled(rect.center(), 5.0, color);
}

/// A rounded label with a coloured dot, e.g. the phone status in the header.
fn pill(ui: &mut Ui, color: Color32, text: &str) {
    Frame::new().fill(CARD).stroke(Stroke::new(1.0, LINE)).corner_radius(20).inner_margin(egui::Margin::symmetric(12, 6)).show(ui, |ui| {
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 8.0;
            dot(ui, color);
            ui.label(RichText::new(text).size(13.5));
        });
    });
}

fn step_icon(ui: &mut Ui, status: &StepStatus, n: usize) {
    let (rect, _) = ui.allocate_exact_size(vec2(28.0, 28.0), Sense::hover());
    let c = rect.center();
    let p = ui.painter();
    match status {
        StepStatus::Pending => {
            p.circle_stroke(c, 13.0, Stroke::new(1.5, LINE));
            p.text(c, Align2::CENTER_CENTER, (n + 1).to_string(), FontId::proportional(12.5), MUTED);
        }
        StepStatus::Running => {
            ui.put(rect, egui::Spinner::new().size(24.0).color(ACCENT));
        }
        StepStatus::Done => {
            p.circle_filled(c, 13.0, GREEN);
            let s = Stroke::new(2.4, BG);
            p.line_segment([c + vec2(-5.0, 0.5), c + vec2(-1.5, 4.0)], s);
            p.line_segment([c + vec2(-1.5, 4.0), c + vec2(5.0, -3.5)], s);
        }
        StepStatus::Failed => {
            p.circle_filled(c, 13.0, RED);
            let s = Stroke::new(2.4, BG);
            p.line_segment([c + vec2(-4.0, -4.0), c + vec2(4.0, 4.0)], s);
            p.line_segment([c + vec2(-4.0, 4.0), c + vec2(4.0, -4.0)], s);
        }
    }
}

/// A thin bar; with no fraction it slides back and forth.
fn bar(ui: &mut Ui, frac: Option<f32>) {
    let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 5.0), Sense::hover());
    let p = ui.painter();
    p.rect_filled(rect, 3, LINE);
    let w = rect.width();
    let fill = match frac {
        Some(f) => Rect::from_min_size(rect.min, vec2(w * f.clamp(0.0, 1.0), rect.height())),
        None => {
            let t = ui.input(|i| i.time) as f32;
            let phase = (t * 0.8).fract();
            let seg = w * 0.3;
            let x = -seg + (w + seg) * phase;
            Rect::from_min_max(pos2(rect.min.x + x.max(0.0), rect.min.y), pos2(rect.min.x + (x + seg).min(w), rect.max.y))
        }
    };
    if fill.width() > 0.0 {
        p.rect_filled(fill, 3, ACCENT);
    }
}

/// Two-segment switch between the sections. Returns the chosen tab.
fn tabs(ui: &mut Ui, current: Tab, enabled: bool) -> Tab {
    let mut chosen = current;
    let (rect, _) = ui.allocate_exact_size(vec2(ui.available_width(), 44.0), Sense::hover());
    ui.painter().rect_filled(rect, 14, CARD);
    ui.painter().rect_stroke(rect, 14, Stroke::new(1.0, LINE), egui::StrokeKind::Inside);
    let half = rect.width() / 2.0;
    for (i, (tab, label)) in [(Tab::Install, "Install"), (Tab::Pairing, "Pairing file")].into_iter().enumerate() {
        let seg = Rect::from_min_size(pos2(rect.min.x + half * i as f32, rect.min.y), vec2(half, rect.height())).shrink(4.0);
        let resp = ui.interact(seg, ui.scope_id().with(("tab", i)), if enabled { Sense::click() } else { Sense::hover() });
        let active = tab == current;
        if active {
            ui.painter().rect_filled(seg, 10, ACCENT_SOFT);
        } else if resp.hovered() && enabled {
            ui.painter().rect_filled(seg, 10, CARD_HI);
        }
        let color = if active { Color32::from_rgb(0x6C, 0xB4, 0xFF) } else if enabled { TEXT } else { MUTED };
        ui.painter().text(seg.center(), Align2::CENTER_CENTER, label, FontId::proportional(15.0), color);
        if resp.clicked() {
            chosen = tab;
        }
    }
    chosen
}

impl eframe::App for App {
    fn ui(&mut self, ui: &mut Ui, _frame: &mut eframe::Frame) {
        // Snapshot, so no lock is held while drawing.
        let (run_mode, run_steps, log, progress, ask_kind, running, outcome, phone) = {
            let s = self.shared.lock().unwrap_or_else(|p| p.into_inner());
            let kind = s.ask.as_ref().map(|(a, _)| match a {
                Ask::Credentials { apple_id } => (0, apple_id.clone().unwrap_or_default(), String::new()),
                Ask::Code { error, sms, unknown, numbers } => (
                    if *unknown { 3 } else { 1 },
                    format!(
                        "{}|{}",
                        if *sms { "sms" } else { "dev" },
                        numbers.iter().map(|(i, n)| format!("{i}={n}")).collect::<Vec<_>>().join(";")
                    ),
                    error.clone().unwrap_or_default(),
                ),
                Ask::Ready { message } => (2, String::new(), message.clone()),
            });
            (s.mode, s.steps.clone(), s.log.clone(), s.progress, kind, s.running, s.outcome.clone(), s.phone.clone())
        };
        if running {
            ui.ctx().request_repaint_after(Duration::from_millis(33));
        }
        // A run belongs to the section that started it; the other section shows a clean slate.
        let tab_mode = if self.tab == Tab::Install { Mode::Install } else { Mode::SendPairing };
        let mine = (run_mode == Mode::Install) == (self.tab == Tab::Install);
        let (steps, outcome, log, progress) =
            if mine { (run_steps, outcome, log, progress) } else { (fresh_steps(), None, Vec::new(), None) };
        let titles = if mine { run_mode.steps() } else { tab_mode.steps() };

        let mut reply: Option<Reply> = None;
        let mut start: Option<Mode> = None;
        let mut next_tab = self.tab;

        egui::CentralPanel::default().frame(Frame::new().fill(BG).inner_margin(24)).show(ui, |ui| {
            egui::ScrollArea::vertical().auto_shrink([false, false]).show(ui, |ui| {
                ui.spacing_mut().item_spacing.y = 14.0;

                // Header
                ui.horizontal(|ui| {
                    logo(ui, 48.0);
                    ui.vertical(|ui| {
                        ui.spacing_mut().item_spacing.y = 0.0;
                        ui.label(bold("Ghosted", 24.0));
                        ui.label(muted(format!("Setup for {PLATFORM}")));
                    });
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        let (c, t) = match &phone {
                            Phone::Checking => (MUTED, "Looking for iPhone".to_string()),
                            Phone::Connected(_) => (GREEN, "iPhone connected".to_string()),
                            Phone::NoPhone => (AMBER, "No iPhone found".to_string()),
                            Phone::NoService => (RED, "Apple Devices missing".to_string()),
                        };
                        pill(ui, c, &t);
                    });
                });

                match &phone {
                    Phone::NoPhone => {
                        ui.label(muted("Plug in your iPhone, unlock it, and tap Trust This Computer."));
                    }
                    Phone::NoService => {
                        ui.label(muted(NO_SERVICE_HINT));
                    }
                    _ => {}
                }

                next_tab = tabs(ui, self.tab, !running && ask_kind.is_none());

                ui.label(muted(match self.tab {
                    Tab::Install => "Downloads the latest Ghosted, signs it with your Apple ID, and installs it over USB.",
                    Tab::Pairing => "Ghosted needs a pairing file from this computer to talk to your iPhone. Send it straight to the app, or save a copy.",
                }));

                // Install-only: signature countdown
                if self.tab == Tab::Install {
                    if let Some(left) = state::days_left(&state::load()) {
                        card(ui, |ui| {
                            ui.horizontal(|ui| {
                                let (c, t) = if left <= 0 {
                                    (RED, "Signature expired. Install again to bring Ghosted back.".to_string())
                                } else if left <= 2 {
                                    (AMBER, format!("Signature runs out in {left} day{}", if left == 1 { "" } else { "s" }))
                                } else {
                                    (GREEN, format!("Signature good for {left} more days"))
                                };
                                dot(ui, c);
                                ui.label(RichText::new(t).size(14.0));
                            });
                        });
                    }
                } else {
                    let st = state::load();
                    card(ui, |ui| {
                        ui.horizontal(|ui| {
                            let (c, t) = match &st.installed_tag {
                                Some(tag) => (GREEN, format!("Ghosted installed ({tag})")),
                                None => (AMBER, "Ghosted not installed from here yet. You can still save a copy.".to_string()),
                            };
                            dot(ui, c);
                            ui.label(RichText::new(t).size(14.0));
                        });
                    });
                }

                // Install-only: the Home Screen name
                if self.tab == Tab::Install {
                    card(ui, |ui| {
                        ui.label(bold("Name under the icon", 15.0));
                        ui.label(muted("iOS fixes the Home Screen name when an app is installed, so it is set here. Leave empty for Ghosted. Install again to apply a change."));
                        let editable = !running && ask_kind.is_none();
                        let resp = ui.add_enabled(
                            editable,
                            TextEdit::singleline(&mut self.app_name).hint_text("Ghosted").char_limit(rename::MAX_LEN).desired_width(f32::INFINITY),
                        );
                        if resp.changed() {
                            let mut st = state::load();
                            st.app_name = rename::clean(&self.app_name);
                            state::save(&st);
                        }
                    });
                }

                // Steps
                card(ui, |ui| {
                    for (i, title) in titles.iter().enumerate() {
                        let (status, detail) = &steps[i];
                        ui.horizontal(|ui| {
                            step_icon(ui, status, i);
                            ui.vertical(|ui| {
                                ui.spacing_mut().item_spacing.y = 1.0;
                                let color = if *status == StepStatus::Pending { MUTED } else { TEXT };
                                ui.label(RichText::new(*title).color(color).size(15.0));
                                if !detail.is_empty() {
                                    let c = if *status == StepStatus::Failed { RED } else { MUTED };
                                    ui.label(RichText::new(detail.as_str()).color(c).size(12.5));
                                }
                            });
                        });
                        if *status == StepStatus::Running && ask_kind.is_none() {
                            bar(ui, progress);
                        }
                        if i + 1 < titles.len() {
                            ui.add_space(2.0);
                        }
                    }
                });

                // A question from the run
                if let (true, Some((kind, a, b))) = (mine, &ask_kind) {
                    card(ui, |ui| match kind {
                        0 => {
                            if self.apple_id.is_empty() {
                                self.apple_id = a.clone();
                            }
                            ui.label(bold("Sign in with your Apple ID", 16.0));
                            ui.label(muted("A free account works. It goes to Apple only and is never saved."));
                            ui.add(TextEdit::singleline(&mut self.apple_id).hint_text("Apple ID (email)").desired_width(f32::INFINITY));
                            let pw = ui.add(
                                TextEdit::singleline(&mut self.password).password(true).hint_text("Password").desired_width(f32::INFINITY),
                            );
                            let enter = pw.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Enter));
                            let ready = !self.apple_id.trim().is_empty() && !self.password.is_empty();
                            ui.horizontal(|ui| {
                                if ui.add_enabled(ready, primary("Continue")).clicked() || (enter && ready) {
                                    reply = Some(Reply::Credentials {
                                        apple_id: self.apple_id.clone(),
                                        password: std::mem::take(&mut self.password),
                                    });
                                }
                                if ui.add(secondary("Cancel")).clicked() {
                                    reply = Some(Reply::Cancel);
                                }
                            });
                        }
                        1 | 3 => {
                            let (method, nums) = a.split_once('|').unwrap_or(("dev", ""));
                            let numbers: Vec<(u32, &str)> = nums
                                .split(';')
                                .filter_map(|p| p.split_once('='))
                                .filter_map(|(i, n)| Some((i.parse().ok()?, n)))
                                .collect();
                            ui.label(bold("Enter the code from Apple", 16.0));
                            if *kind == 3 {
                                ui.label(muted("Choose where Apple should send your code."));
                            } else if method == "sms" {
                                ui.label(muted("Apple texted a 6-digit code to your phone."));
                            } else {
                                ui.label(muted("Apple should show a prompt on your other Apple devices. Tap Allow, then type the 6-digit code here."));
                            }
                            if !b.is_empty() {
                                ui.label(RichText::new(b.as_str()).color(RED).size(13.0));
                            }
                            if *kind == 1 {
                                let resp = ui.add(
                                    TextEdit::singleline(&mut self.code)
                                        .hint_text("000000")
                                        .font(FontId::monospace(22.0))
                                        .char_limit(6)
                                        .desired_width(f32::INFINITY),
                                );
                                let enter = resp.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Enter));
                                let ready = self.code.trim().len() == 6;
                                if ui.add_enabled(ready, primary("Verify").min_size(vec2(ui.available_width(), 46.0))).clicked() || (enter && ready) {
                                    reply = Some(Reply::Code(std::mem::take(&mut self.code)));
                                }
                            }
                            ui.label(muted("Didn't get a code?"));
                            ui.horizontal_wrapped(|ui| {
                                if *kind == 1 && ui.button("Send again").clicked() {
                                    reply = Some(Reply::Resend);
                                }
                                if ui.button("Use my Apple devices").clicked() {
                                    reply = Some(Reply::Devices);
                                }
                                for (id, n) in &numbers {
                                    if ui.button(format!("Text {n}")).clicked() {
                                        reply = Some(Reply::Sms(*id));
                                    }
                                }
                                if ui.button("Cancel").clicked() {
                                    reply = Some(Reply::Cancel);
                                }
                            });
                        }
                        _ => {
                            ui.label(bold("One thing on your iPhone", 16.0));
                            ui.label(muted(b.as_str()));
                            ui.horizontal(|ui| {
                                if ui.add(primary("Continue")).clicked() {
                                    reply = Some(Reply::Ready);
                                }
                                if ui.add(secondary("Cancel")).clicked() {
                                    reply = Some(Reply::Cancel);
                                }
                            });
                        }
                    });
                }

                // Result
                match &outcome {
                    Some(Ok(())) => card(ui, |ui| {
                        ui.horizontal(|ui| {
                            dot(ui, GREEN);
                            ui.vertical(|ui| {
                                match run_mode {
                                    Mode::Install => {
                                        ui.label(bold("Installed", 16.0));
                                        ui.label(muted("Next, give Ghosted its pairing file. If asked on the iPhone, trust your Apple ID in Settings > General > VPN & Device Management and turn on Developer Mode."));
                                        if ui.add(primary("Next: pairing file")).clicked() {
                                            next_tab = Tab::Pairing;
                                        }
                                    }
                                    Mode::SendPairing => {
                                        ui.label(bold("All set", 16.0));
                                        ui.label(muted("Open Ghosted on your iPhone; it picks the file up by itself."));
                                    }
                                    Mode::SavePairing => {
                                        ui.label(bold("Saved", 16.0));
                                        ui.label(muted(state::pairing_dir().display().to_string()));
                                        if ui.add(secondary("Show in folder")).clicked() {
                                            let _ = std::process::Command::new(OPEN_CMD).arg(state::pairing_dir()).spawn();
                                        }
                                    }
                                }
                            });
                        });
                    }),
                    Some(Err(e)) => card(ui, |ui| {
                        ui.horizontal(|ui| {
                            dot(ui, RED);
                            ui.vertical(|ui| {
                                ui.label(bold("That didn't work", 16.0));
                                ui.label(RichText::new(e.as_str()).color(MUTED).size(13.0));
                            });
                        });
                    }),
                    None => {}
                }

                // Actions
                if ask_kind.is_none() {
                    let can = !running && matches!(phone, Phone::Connected(_));
                    let width = ui.available_width();
                    match self.tab {
                        Tab::Install => {
                            let label = match (&outcome, running) {
                                (_, true) => "Working…",
                                (Some(Ok(())), _) => "Install again",
                                (Some(Err(_)), _) => "Try again",
                                _ => "Install Ghosted",
                            };
                            if ui.add_enabled(can, primary(label).min_size(vec2(width, 46.0))).clicked() {
                                start = Some(Mode::Install);
                            }
                        }
                        Tab::Pairing => {
                            let sending = if running { "Working…" } else { "Send to Ghosted" };
                            let can_send = can && state::load().bundle_id.is_some();
                            if ui.add_enabled(can_send, primary(sending).min_size(vec2(width, 46.0))).clicked() {
                                start = Some(Mode::SendPairing);
                            }
                            if ui.add_enabled(can, secondary("Save a copy to this computer").min_size(vec2(width, 44.0))).clicked() {
                                start = Some(Mode::SavePairing);
                            }
                        }
                    }
                }

                // Details
                if !log.is_empty() {
                    ui.horizontal(|ui| {
                        let label = if self.show_details { "Hide details" } else { "Show details" };
                        if ui.add(Button::new(muted(label)).frame(false)).clicked() {
                            self.show_details = !self.show_details;
                        }
                        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                            if self.show_details && ui.add(Button::new(muted("Copy")).frame(false)).clicked() {
                                ui.ctx().copy_text(log.join("\n"));
                            }
                        });
                    });
                    if self.show_details {
                        Frame::new().fill(Color32::from_rgb(0x0E, 0x12, 0x19)).corner_radius(12).inner_margin(12).show(ui, |ui| {
                            ui.set_width(ui.available_width());
                            for line in &log {
                                ui.label(RichText::new(line.as_str()).monospace().size(12.0).color(MUTED));
                            }
                        });
                    }
                }
            });
        });

        self.tab = next_tab;
        if let Some(r) = reply {
            let ask = self.shared.lock().unwrap_or_else(|p| p.into_inner()).ask.take();
            if let Some((_, tx)) = ask {
                let _ = tx.send(r);
            }
        }
        if let Some(mode) = start {
            self.start(mode);
        }
    }
}
