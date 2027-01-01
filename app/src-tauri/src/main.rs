// MiniGroove: 決まったジャンルの YouTube のプレイリストを、小さい窓の中の公式の埋め込みプレイヤーで鳴らす。
//
// Rust の側がすること: 枠の無い窓、タスクトレイ、窓を隠す・出すときの知らせ、リンクを既定のブラウザで開く、
// 窓の位置を覚える、二重に起動しない。
// 画面（app/ui）がすること: プレイヤー、ジャンルの切り替えと設定、シャッフル・繰り返し・音量。
//
// 引数（開発のときだけ使う）:
//   --log <ファイル>    プレイヤーの出来事を書くファイル。動きを確かめるための物で、画面には出さない
//   --profile <名前>    設定の置き場を、ふだんとは別にする（アプリの ID の後ろに名前を付ける）。
//                       利用者の設定・ジャンル・窓の位置に触れずに、動いているふだんの MiniGroove の横で試せる

// リリース版では、コンソールのウィンドウを出さない。
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::fs::{File, OpenOptions};
use std::io::Write;
use std::sync::Mutex;

use tauri::menu::{CheckMenuItem, Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::webview::PageLoadEvent;
use tauri::window::Color;
use tauri::{AppHandle, Emitter, Manager, State, WebviewUrl, WebviewWindowBuilder, WindowEvent, Wry};
use tauri_plugin_window_state::{AppHandleExt, StateFlags};

/// 窓が見えているかを、画面へ知らせる出来事の名前。見えなくなったら、画面は再生を止める
/// （YouTube の決まり: 見えないプレイヤーで鳴らさない）。
const EVENT_WINDOW_VISIBLE: &str = "window-visible";
/// タスクトレイのメニューでジャンルが選ばれたことを、画面へ知らせる出来事の名前。
const EVENT_SELECT_GENRE: &str = "select-genre";

struct DebugLog(Mutex<Option<File>>);

/// 画面から来た 1 行を、--log のファイルに書く。--log が無ければ、何もしない。
#[tauri::command]
fn debug_log(log: State<DebugLog>, line: String) {
    if let Ok(mut guard) = log.0.lock() {
        if let Some(file) = guard.as_mut() {
            let _ = writeln!(file, "{line}");
            let _ = file.flush();
        }
    }
}

/// 決まったリンクを、既定のブラウザで開く。画面から好きな URL を渡せないように、名前で選ぶ。
#[tauri::command]
fn open_link(which: String) {
    let url = match which.as_str() {
        "terms" => "https://www.youtube.com/t/terms",
        "privacy" => "https://policies.google.com/privacy",
        _ => return,
    };
    let _ = std::process::Command::new("explorer.exe").arg(url).spawn();
}

/// アプリを終える。画面のボタンには付けない（終わるのは、タスクトレイの Quit）。
/// 動きを確かめる道具（app/scripts/drive.ps1）が、ふつうの終わり方をさせるために呼ぶ。
#[tauri::command]
fn quit_app(app: AppHandle) {
    app.exit(0);
}

/// タスクトレイのメニューを、いまのジャンルの一覧で作り直す。
#[tauri::command]
fn set_tray_genres(app: AppHandle, names: Vec<String>, current: Option<usize>) -> Result<(), String> {
    let menu = build_tray_menu(&app, &names, current).map_err(|e| e.to_string())?;
    if let Some(tray) = app.tray_by_id("main") {
        tray.set_menu(Some(menu)).map_err(|e| e.to_string())?;
    }
    Ok(())
}

fn build_tray_menu(app: &AppHandle, names: &[String], current: Option<usize>) -> tauri::Result<Menu<Wry>> {
    let menu = Menu::new(app)?;
    menu.append(&MenuItem::with_id(app, "open", "Open MiniGroove", true, None::<&str>)?)?;
    if !names.is_empty() {
        menu.append(&PredefinedMenuItem::separator(app)?)?;
        for (i, name) in names.iter().enumerate() {
            // Windows のメニューでは & が下線の印になるので、字として出すために重ねる。
            let label = name.replace('&', "&&");
            let item = CheckMenuItem::with_id(app, format!("genre:{i}"), label, true, current == Some(i), None::<&str>)?;
            menu.append(&item)?;
        }
    }
    menu.append(&PredefinedMenuItem::separator(app)?)?;
    menu.append(&MenuItem::with_id(app, "quit", "Quit", true, None::<&str>)?)?;
    Ok(menu)
}

/// 窓を出して、前に持ってくる。画面には「見えるようになった」と知らせる（止めていた曲の続きを鳴らす）。
fn show_main_window(app: &AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
        let _ = app.emit(EVENT_WINDOW_VISIBLE, true);
    }
}

fn arg_value(args: &[String], name: &str) -> Option<String> {
    args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned()
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let log = arg_value(&args, "--log").and_then(|path| OpenOptions::new().create(true).append(true).open(path).ok());

    let mut context = tauri::generate_context!();
    if let Some(profile) = arg_value(&args, "--profile") {
        let suffix: String = profile.chars().filter(|c| c.is_ascii_alphanumeric()).collect();
        if !suffix.is_empty() {
            let identifier = format!("{}.{}", context.config().identifier, suffix);
            context.config_mut().identifier = identifier;
        }
    }

    tauri::Builder::default()
        // 二重に起動しない。2 つめはすぐ終わり、動いている方の窓を出す。
        // 2 つめがタスクトレイのアイコンなどを作る前に終わるよう、最初に登録する。
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            show_main_window(app);
        }))
        // 窓の位置を覚える（大きさは変えられないので、位置だけ）。
        .plugin(tauri_plugin_window_state::Builder::default().with_state_flags(StateFlags::POSITION).build())
        .manage(DebugLog(Mutex::new(log)))
        .invoke_handler(tauri::generate_handler![debug_log, open_link, quit_app, set_tray_genres])
        .setup(|app| {
            let window = WebviewWindowBuilder::new(app, "main", WebviewUrl::App("index.html".into()))
                .title("MiniGroove")
                .inner_size(640.0, 347.0)
                // 覚えた位置が無いときは、画面のまんなかに出す。覚えた位置があれば、後からそこへ動く。
                .center()
                .resizable(false)
                .maximizable(false)
                // 題の帯は画面の側で描く。影を付けると、Windows 11 では角が丸くなる。
                .decorations(false)
                .shadow(true)
                // YouTube は、プレイヤーを置くページの出どころ（Referer）が HTTPS であることを求める。
                .use_https_scheme(true)
                // 開いた直後に白い窓が見えないようにする。地の色をパネルの色にし、
                // ページを読み終わるまで窓を出さない。
                .background_color(Color(0x1b, 0x1c, 0x20, 0xff))
                .visible(false)
                .on_page_load(|window, payload| {
                    if matches!(payload.event(), PageLoadEvent::Finished) {
                        let _ = window.show();
                    }
                })
                .build()?;

            // 閉じる操作（Alt+F4 など）では終わらず、窓を隠してタスクトレイに残る。終わるのは、メニューの Quit。
            // 最小化されたとき・戻ったときも、画面へ知らせる。
            let handle = app.handle().clone();
            let watched = window.clone();
            window.on_window_event(move |event| match event {
                WindowEvent::CloseRequested { api, .. } => {
                    api.prevent_close();
                    let _ = handle.emit(EVENT_WINDOW_VISIBLE, false);
                    let _ = watched.hide();
                    // 窓の位置は終わるときに書かれるが、ここでも書いておく（Windows を終えるときなどに備える）。
                    let _ = handle.save_window_state(StateFlags::POSITION);
                }
                WindowEvent::Resized(_) => {
                    let minimized = watched.is_minimized().unwrap_or(false);
                    let visible = watched.is_visible().unwrap_or(false);
                    let _ = handle.emit(EVENT_WINDOW_VISIBLE, visible && !minimized);
                }
                _ => {}
            });

            let menu = build_tray_menu(app.handle(), &[], None)?;
            let mut tray = TrayIconBuilder::with_id("main")
                .tooltip("MiniGroove")
                .menu(&menu)
                .show_menu_on_left_click(false)
                .on_menu_event(|app, event| {
                    let id = event.id.as_ref();
                    if id == "open" {
                        show_main_window(app);
                    } else if id == "quit" {
                        app.exit(0);
                    } else if let Some(index) = id.strip_prefix("genre:").and_then(|n| n.parse::<usize>().ok()) {
                        // 窓を出してから鳴らす（見えないプレイヤーで鳴らさない）。
                        show_main_window(app);
                        let _ = app.emit(EVENT_SELECT_GENRE, index);
                    }
                })
                .on_tray_icon_event(|tray, event| {
                    // 左クリックで窓を出す。右クリックはメニュー。
                    if let TrayIconEvent::Click {
                        button: MouseButton::Left,
                        button_state: MouseButtonState::Up,
                        ..
                    } = event
                    {
                        show_main_window(tray.app_handle());
                    }
                });
            if let Some(icon) = app.default_window_icon() {
                tray = tray.icon(icon.clone());
            }
            tray.build(app)?;
            Ok(())
        })
        .run(context)
        .expect("MiniGroove を起動できなかった");
}
