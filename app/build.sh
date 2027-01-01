#!/usr/bin/env bash
# アプリをビルドする。WSL から呼ぶ。
#   app/build.sh              組んで、MiniGroove.exe を置く。置き先は、インストールしてあればインストール先
#                             （exe を置き換える）、無ければ利用者の「ダウンロード」フォルダ
#   app/build.sh -NoInstall   組むだけ（どこにも置かない。試すときに使う）
#   app/build.sh -Installer   組んで、インストーラにまとめ、「ダウンロード」フォルダに MiniGroove-<版>-setup.exe を置く。
#                             インストーラは動かさない（動かすのは利用者）。まとめるのも、組んだ PC で行う
#   app/build.sh -Local       速い PC に頼む設定があっても、この PC で組む
#
# ビルドを、速い PC に頼める（頼む先が決めてあるときだけ。決めてなければ、いつもこの PC で組む）。
#   - 頼む先と、運ぶ道具の場所は、PC ごとの値から読む: 環境変数か、リポジトリの直下の .env（git に入れない）の
#     MINIGROOVE_BUILD_HOST（ssh で入る名前）と MINIGROOVE_BUILD_TOOL（道具のパス）。どちらかが無ければ頼まない
#   - 頼む先には、作業ツリーを送り（.git・.env は送らない）、このスクリプトをそこで走らせ、できた exe を持ち帰る。
#     持ち帰った exe は、この PC で組んだときと同じ場所（%LOCALAPPDATA%\minigroove-dev\target\release）に入る
#   - 頼む先に入れないときは、わけを出して止まる（黙ってこの PC で組まない）。この PC で組むなら -Local
#   - 頼む先では --locked で組む（Cargo.lock を書き変えない）。頼む前に、この PC で Cargo.lock を Cargo.toml に合わせて直す
#     （組まない。数秒）。依存を変えたあとも、そのまま頼める
#   - 頼む先では、組むことと、インストーラにまとめることだけ。「ダウンロード」にも、動いているアプリにも触らない。
#     インストーラにまとめる道具（Tauri の CLI）は、頼む先の %LOCALAPPDATA%\minigroove-dev\tools に入る（最初の 1 回）
# 組むところと「ダウンロード」に置くところは、app/build.ps1 が行う。
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"

local_only=0
no_install=0
installer=0
for a in "$@"; do
  case "$a" in
    -Local) local_only=1 ;;
    -NoInstall) no_install=1 ;;
    -Installer) installer=1 ;;
    *)
      echo "使い方: app/build.sh [-NoInstall | -Installer] [-Local]" >&2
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

# 頼まれて組んでいるとき: 組む（-Installer なら、インストーラにまとめる）だけ。さらに頼まない。
# 「ダウンロード」にも、動いているアプリにも触らない
if [ -n "${REMOTE_BUILD_FOR:-}" ]; then
  case "$REMOTE_BUILD_FOR" in
    *[!A-Za-z0-9_-]*)
      echo "app/build.sh: 頼んだ PC の名前が読めない。" >&2
      exit 64
      ;;
  esac
  # 途中のファイルは、頼んだ PC ごとに分ける
  target_name="target-remote\\$REMOTE_BUILD_FOR"
  if [ "$installer" = 1 ]; then
    build_ps1 -NoInstall -Installer -Locked -TargetName "$target_name"
  else
    build_ps1 -NoInstall -Locked -TargetName "$target_name"
  fi
  # WSL の cp で写す（Windows のプログラムが WSL のフォルダーにじかに書くと、次の回に消せなくなる）。
  # 組み直しが無かったときも、毎回写す（写さないと、頼んだ PC に別のソースの exe が残る）
  mkdir -p "$REMOTE_BUILD_OUT/release"
  cp -p "$(wslpath -u "$stage\\$target_name\\release\\MiniGroove.exe")" "$REMOTE_BUILD_OUT/release/"
  if [ "$installer" = 1 ]; then
    mkdir -p "$REMOTE_BUILD_OUT/release/bundle/nsis"
    cp -p "$(wslpath -u "$stage\\$target_name\\release\\bundle\\nsis")"/*-setup.exe "$REMOTE_BUILD_OUT/release/bundle/nsis/"
  fi
  exit 0
fi

started=$SECONDS
if [ "$local_only" = 0 ] && [ -n "$host" ] && [ -n "$tool" ] && [ "$(uname -m)" = x86_64 ]; then
  if [ ! -x "$tool" ]; then
    echo "app/build.sh: ビルドを運ぶ道具が無い（MINIGROOVE_BUILD_TOOL を見る）。この PC で組むなら -Local を付ける。" >&2
    exit 69
  fi
  # 頼む先は --locked で組むので、先に、この PC で Cargo.lock を Cargo.toml に合わせておく（組まない）
  build_ps1 -LockOnly
  remote_args=()
  if [ "$installer" = 1 ]; then remote_args+=(-Installer); fi
  # Tauri がビルドのときにソースの中に作るフォルダー（gen）は送らない
  rc=0
  "$tool" --host "$host" --name minigroove --src "$repo/" --exclude app/src-tauri/gen \
    --out "$(wslpath -u "$stage\\target")" -- app/build.sh "${remote_args[@]}" || rc=$?
  if [ "$rc" != 0 ]; then
    echo "app/build.sh: 頼んだビルドが終わらなかった（終わりの値 $rc）。この PC では組んでいない。この PC で組むなら -Local を付ける。" >&2
    exit "$rc"
  fi
  echo "速い PC に頼んで組んだ（$((SECONDS - started)) 秒）"
  if [ "$installer" = 1 ]; then
    build_ps1 -InstallOnly -Installer
  elif [ "$no_install" = 1 ]; then
    echo "built: $stage\\target\\release\\MiniGroove.exe"
  else
    build_ps1 -InstallOnly
  fi
else
  if [ "$installer" = 1 ]; then build_ps1 -Installer; elif [ "$no_install" = 1 ]; then build_ps1 -NoInstall; else build_ps1; fi
  echo "この PC で組んだ（$((SECONDS - started)) 秒）"
fi
