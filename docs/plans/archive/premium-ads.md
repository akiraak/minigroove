# アプリの中で YouTube にログインできるか、してよいかを調べる（広告）

タスク: [DONE.md](../../../DONE.md) の「WebView の中で YouTube にログインできるか、してよいかを調べる」

## 目的・背景

MiniGroove は、窓の中の YouTube の公式の埋め込みプレイヤーで曲を流す。アプリの中（WebView2）では YouTube にログインしていないので、YouTube の有料会員でも、広告が出る。作業中の BGM としては、曲の間に広告が入るのがいちばん気になる所になる。

アプリの中でログインすれば、有料会員の「広告なし」が効くかもしれない。ただし、Google のログインをアプリの中の WebView で行うことには、Google の決まりがある。作る前に調べて、利用者に見せて決める（`AGENTS.md` の「守ること」）。

2026-12-31、利用者「広告の調査をやって」。

## 対応方針

調べるだけ。アプリのコードは変えない（ログインの画面は作らない）。

1. **効くのか:** 埋め込みプレイヤーは、ログインしている有料会員に広告を出さないのか（公式のページ）。
2. **できるのか:** WebView2 の中で Google にログインできるのか。埋め込みプレイヤー（ほかのサイトの中の枠）に、ログインの Cookie が届くのか（公式のページと、実機で Cookie の様子を見る）。
3. **してよいのか:** Google・YouTube の決まり（アプリの中の WebView でのログイン、広告、プレイヤー）。
4. 取れる案を並べて、利用者に見せる。

広告を止める・飛ばす・塞ぐ作りは、調べる対象にしない（YouTube の決まりで禁止。`AGENTS.md`）。
利用者のアカウントでのログインは、エージェントは行わない。

## 影響範囲

- この文書と `TODO.md` だけ。調べた結果で作る物が決まったら、別のタスクにする。

## テスト方針

- 実機で見るのは、ログインしていない状態での Cookie の様子まで（`--profile test` の置き場で）。
- ログインして広告が消えるかは、利用者のアカウントが要るので、エージェントは確かめない。確かめていないことは、そう書く。

## 決まったこと（2027-01-01）

利用者が、下の「取れる案」から **案 3（アプリの中でログインする）** を選んだ。作った物と確かめた結果は [youtube-account.md](../youtube-account.md)（済んだら [archive/youtube-account.md](youtube-account.md)）。

下の「2. できるのか」の (b) に書いた「Cookie が枠に届かない」は、追跡防止が既定のままのときの話。追跡防止を切れば届くことを、2027-01-01 に確かめた（同じ文書）。

## 結果（2026-12-31）

公式のページを読み、アプリの Cookie の様子を実機で見た。法律の助言ではない。引用は、読んだ日の原文。

### まとめ

**アプリの中でのログインは、作らない方がよい。** Google は、ほかのアプリに埋め込まれたブラウザからのログインを認めていない。そのうえ、ログインできたとしても、いまの作りでは、ログインの Cookie が埋め込みプレイヤーに届かない。どちらも、抜け道を作れば越えられるかもしれないが、決まりの向きに逆らう作りになる。

### 1. 効くのか（ログインしている有料会員は、埋め込みプレイヤーで広告が出ないのか）

はっきり書いたページは無い。「出ない」とも「出る」とも書かれていない。

| 書かれていること | 出どころ |
| --- | --- |
| "If you're not signed in, you may see ads on YouTube videos." | [I see ads on YouTube videos](https://support.google.com/youtube/answer/7437519?hl=en) |
| ほかのアプリの中で見るとき: "To avoid seeing ads, log in to the account associated with your YouTube Premium membership in the lightweight browser." | 同じ |
| ほかのサイトに埋め込まれた動画: "If you're watching a YouTube video embedded on a website, make sure you're not blocking YouTube cookies." | 同じ |
| "Ad-free videos are supported across all devices and platforms with access to YouTube"（埋め込みプレイヤーには触れていない） | [Use your YouTube Premium benefits](https://support.google.com/youtube/answer/6308116?hl=en) |

読み（エージェント）: ログインの Cookie が埋め込みプレイヤーに届けば、広告は出なくなる見込みが高い。約束はされていない。

### 2. できるのか

**(a) アプリの中の WebView で、Google にログインできるか。** Google は、埋め込みのブラウザからのログインを止めている。WebView2 の名前は、どのページにも出てこない。実際に止められるかは、確かめていない（利用者のアカウントが要る）。

| 書かれていること | 出どころ |
| --- | --- |
| "Google Account sign-ins from all embedded frameworks will be blocked starting on January 4, 2021." "We do not allow sign-in from browsers based on frameworks like CEF or Embedded Internet Explorer." | [Guidance to developers affected by our effort to block less secure browsers and applications](https://developers.googleblog.com/2020/08/guidance-for-our-effort-to-block-less-secure-browser-and-apps.html)（2020-08-28） |
| ログインできないブラウザの例: "Are embedded in a different application" | [Sign in with a supported browser](https://support.google.com/accounts/answer/7675428?hl=en) |
| ブラウザの条件: "The browser must not use another browser's User-Agent string"、"The browser must not proxy or alter the network communication." | 上の 2020 年のページ |

アプリの WebView2 は、自分のことを Edge と同じ User-Agent で名乗り、別の欄（brands）に "Microsoft Edge WebView2" と出している（実機で見た）。Google の側から、埋め込みだと分かる。

**(b) ログインできたとして、その Cookie が埋め込みプレイヤーに届くか。** いまの作りでは、届かない（実機で見た。2026-12-31、WebView2 159）。

- アプリの窓（`https://tauri.localhost`）の中の YouTube の枠が持っている Cookie は 5 個で、全部が「この窓の中だけ」に区切られていた（partitioned。`topLevelSite` が `https://tauri.localhost`）。
- 枠の中で聞くと、区切られていない Cookie は使えない（`document.hasStorageAccess()` が `false`）。プレイヤーも、ログインしていないと判断していた（`LOGGED_IN` が `false`）。
- つまり、同じアプリの別の窓で youtube.com にログインしても、その Cookie は枠には渡らない。渡すには、WebView2 の追跡防止やほかのサイトの Cookie の設定をゆるめる必要がある（WebView2 の既定は Balanced。[CoreWebView2TrackingPreventionLevel](https://learn.microsoft.com/en-us/dotnet/api/microsoft.web.webview2.core.corewebview2trackingpreventionlevel)）。ゆるめれば届くかは、確かめていない。

### 3. してよいのか

| 決まり | 出どころ |
| --- | --- |
| 埋め込みのブラウザからのログインは認めない（上の 2 の (a)） | Google の 2020 年のページ、ヘルプ |
| "A developer must not direct a Google OAuth 2.0 authorization request to an embedded user-agent"（OAuth の要求についての決まり。ふつうのログインの画面を開くことには、直接は触れていない） | [Google OAuth 2.0 Policies](https://developers.google.com/identity/protocols/oauth2/policies)（2026-08-05 更新） |
| アプリは、利用者の YouTube のログイン情報を求めない・集めない・保存しない（"don't, and do not make attempts to, request, collect, or store users' YouTube login credentials"） | [YouTube API Services Developer Policies](https://developers.google.com/youtube/terms/developer-policies) |
| 埋め込みプレイヤーは、ログインを要らない物として作られている（"does not require authorization"） | 同じ（III.D.2） |
| 広告を止める・差し替える・妨げるのは禁止（前に調べた。III.I.5） | 同じ。`decide-spec.md` |
| "You should not reuse your Google account password on third-party applications." | [YouTube の利用規約](https://www.youtube.com/t/terms) |

読み（エージェント）:

- アプリの中に Google のログインの画面を出すことは、Google が「認めない」と書いている形そのもの。自分だけで使うアプリの例外は、書かれていない。
- 止められたときに、User-Agent を変える・検出を避ける、はしない（ブラウザの条件に反する）。
- 利用者が自分のブラウザで YouTube にログインしていること自体は、何の決まりにも触れない。

### 取れる案

1. **いまのまま（広告は出る）。** 何も変えない。決まりの心配が無い。
2. **「YouTube で開く」を足す。** ジャンルを、ふだん使っているブラウザ（ログイン済み）の YouTube で開くボタンを足す。開いたら、アプリの中の再生は止める。有料会員の「広告なし」が確実に効く。曲はブラウザのタブで鳴るので、アプリの音量・シャッフル・繰り返しは効かない。作る量は少ない。仕様を決めたときの案 B（`decide-spec.md`）を、切り替えられる形で足すことになる。
3. **アプリの中でログインする。** 勧めない。Google が認めない形で、止められるかどうかも、Cookie が届くかどうかも確かめられていない。作るなら、利用者のアカウントで試すことになる。

### 確かめていないこと

- 利用者のアカウントでのログイン（エージェントは行わない）。WebView2 で実際に止められるか、ログインすれば広告が消えるか。
- WebView2 の設定をゆるめれば、Cookie が枠に届くか。
- Developer Policies は、ページの後ろの方が読み取りの途中で切れた。前に読んだ分（`decide-spec.md` の III.I）と合わせて書いた。2019 年の Google のセキュリティのブログは、本文が取れなかった。
