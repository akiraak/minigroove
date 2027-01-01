#!/usr/bin/env bash
# アプリをビルドする。WSL から呼ぶ。
#   app/build.sh              組んで、利用者の「ダウンロード」フォルダに MiniGroove.exe を置く
#   app/build.sh -NoInstall   組むだけ（「ダウンロード」には置かない。試すときに使う）
#   app/build.sh -Local       速い PC に頼む設定があっても、この PC で組む
#
# ビルドを、速い PC に頼める（頼む先が決めてあるときだけ。決めてなければ、いつもこの PC で組む）。
#   - 頼む先と、運ぶ道具の場所は、PC ごとの値から読む: 環境変数か、リポジトリの直下の .env（git に入れない）の
#     MINIGROOVE_BUILD_HOST（ssh で入る名前）と MINIGROOVE_BUILD_TOOL（道具のパス）。どちらかが無ければ頼まない
#   - 頼む先には、作業ツリーを送り（.git・.env は送らない）、このスクリプトをそこで走らせ、できた exe を持ち帰る。
#     持ち帰った exe は、この PC で組んだときと同じ場所（%LOCALAPPDATA%\minigroove-dev\target\release）に入る
#   - 頼む先に入れないときは、わけを出して止まる（黙ってこの PC で組まない）。この PC で組むなら -Local
#   - 頼む先では --locked で組む（Cargo.lock を書き変えない）。依存を変えたあとは、いちど -Local で組んで Cargo.lock を直す
#   - 頼む先では、組むだけ。「ダウンロード」にも、動いているアプリにも触らない
# 組むところと「ダウンロード」に置くところは、app/build.ps1 が行う。
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"

local_only=0
no_install=0
for a in "$@"; do
  case "$a" in
    -Local) local_only=1 ;;
    -NoInstall) no_install=1 ;;
    *)
      echo "使い方: app/build.sh [-NoInstall] [-Local]" >&2
      exit 64
      ;;
  esac
done

# PC ごとの値（環境変数が先、無ければ .env）
val() {
  local v="${!1:-}"
  [ -n "$v" ] || v="$(sed -n "s/^$1=//p" "$repo/.env" 2> /dev/null | tail -n 1 | tr -d '\r"'"'"' ')"
  printf '%s' "$v"
}
host="$(val MINIGROOVE_BUILD_HOST)"
tool="$(val MINIGROOVE_BUILD_TOOL)"

# ssh の中では Windows の命令が PATH に無いので、場所で書く。cmd.exe は WSL のフォルダーをカレントにできないので、C: に移ってから呼ぶ
cmd=/mnt/c/Windows/System32/cmd.exe
powershell=/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe
cd /mnt/c
stage="$("$cmd" /d /c 'echo %LOCALAPPDATA%' | tr -d '\r')\\minigroove-dev"

build_ps1() {
  local rc=0
  "$powershell" -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$repo/app/build.ps1")" "$@" 2>&1 | tr -d '\r' || rc=$?
  return "$rc"
}

# 頼まれて組んでいるとき: 組むだけ。さらに頼まない。「ダウンロード」にも、動いているアプリにも触らない
if [ -n "${REMOTE_BUILD_FOR:-}" ]; then
  case "$REMOTE_BUILD_FOR" in
    *[!A-Za-z0-9_-]*)
      echo "app/build.sh: 頼んだ PC の名前が読めない。" >&2
      exit 64
      ;;
  esac
  # 途中のファイルは、頼んだ PC ごとに分ける
  target_name="target-remote\\$REMOTE_BUILD_FOR"
  build_ps1 -NoInstall -Locked -TargetName "$target_name"
  # WSL の cp で写す（Windows のプログラムが WSL のフォルダーにじかに書くと、次の回に消せなくなる）。
  # 組み直しが無かったときも、毎回写す（写さないと、頼んだ PC に別のソースの exe が残る）
  mkdir -p "$REMOTE_BUILD_OUT/release"
  cp -p "$(wslpath -u "$stage\\$target_name\\release\\MiniGroove.exe")" "$REMOTE_BUILD_OUT/release/"
  exit 0
fi

started=$SECONDS
if [ "$local_only" = 0 ] && [ -n "$host" ] && [ -n "$tool" ] && [ "$(uname -m)" = x86_64 ]; then
  if [ ! -x "$tool" ]; then
    echo "app/build.sh: ビルドを運ぶ道具が無い（MINIGROOVE_BUILD_TOOL を見る）。この PC で組むなら -Local を付ける。" >&2
    exit 69
  fi
  # Tauri がビルドのときにソースの中に作るフォルダー（gen）は送らない
  rc=0
  "$tool" --host "$host" --name minigroove --src "$repo/" --exclude app/src-tauri/gen \
    --out "$(wslpath -u "$stage\\target")" -- app/build.sh || rc=$?
  if [ "$rc" != 0 ]; then
    echo "app/build.sh: 頼んだビルドが終わらなかった（終わりの値 $rc）。この PC では組んでいない。この PC で組むなら -Local を付ける。" >&2
    exit "$rc"
  fi
  echo "速い PC に頼んで組んだ（$((SECONDS - started)) 秒）"
  if [ "$no_install" = 1 ]; then
    echo "built: $stage\\target\\release\\MiniGroove.exe"
  else
    build_ps1 -InstallOnly
  fi
else
  if [ "$no_install" = 1 ]; then build_ps1 -NoInstall; else build_ps1; fi
  echo "この PC で組んだ（$((SECONDS - started)) 秒）"
fi
