#!/usr/bin/env bash
#
# editprompt を Claude Code の pane のすぐ左に、ウィンドウ幅の 40% の pane として開く。
# - Claude Code の pane の幅をできるだけ保ち、必要な幅は左右に隣接する pane を縮めて確保する
#   (隣接する pane には最低 EDITPROMPT_SIDE_MIN_COLS 列を残す。足りなければ Claude 側が縮む)
# - editprompt を閉じると、起動前のレイアウトに戻す
#
# 使い方 (tmux.conf):
#   run-shell '~/dotfiles/scripts/editprompt-side.sh #{pane_id}'
#
# 環境変数:
#   EDITPROMPT_SIDE_WIDTH     editprompt の pane の幅。"40%" (ウィンドウ幅に対する割合) か列数 (既定: 40%)
#   EDITPROMPT_SIDE_MIN_COLS  隣接する pane と Claude Code の pane に残す最低幅 (既定: 20)

set -u

readonly SIDE_WIDTH="${EDITPROMPT_SIDE_WIDTH:-40%}"
readonly MIN_COLS="${EDITPROMPT_SIDE_MIN_COLS:-20}"
# editprompt の pane に付ける目印 (pane option)。二重起動の検出に使う
readonly MARK='@editprompt_side'

#######################################
# tmux のステータスラインにエラーを表示して終了する。
# Arguments:
#   $1 表示するメッセージ
#######################################
die() {
  # -l: メッセージをフォーマットとして展開せず、そのまま表示する (#(...) などを解釈させない)
  tmux display-message -l "editprompt-side: $1" 2>/dev/null || echo "editprompt-side: $1" >&2
  exit 1
}

#######################################
# 対象 pane の tmux フォーマット変数を 1 つ取得する。
# Arguments:
#   $1 tmux のフォーマット文字列 (例: '#{pane_width}')
# Outputs:
#   展開した値
#######################################
pane_fmt() {
  tmux display-message -p -t "$target" "$1"
}

#######################################
# Claude の pane に左右どちらかで隣接する pane を探し、縮められる列数を求める。
# tmux は境界に最も近い列から縮めるため、その列だけを対象にして最低幅を守る。
# Arguments:
#   $1 right または left
# Outputs:
#   "<隣接する pane の id> <縮められる列数>" (隣接する pane が無ければ何も出力しない)
#######################################
neighbor_slack() {
  tmux list-panes -t "$window" -F '#{pane_id} #{pane_left} #{pane_right} #{pane_top} #{pane_bottom} #{pane_width}' |
    awk -v side="$1" -v l="$left" -v r="$right" -v t="$top" -v b="$bottom" -v min="$MIN_COLS" '
      $4 > b || $5 < t { next }
      (side == "right" && $2 == r + 2) || (side == "left" && $3 == l - 2) {
        if (id == "" || $6 < w) { id = $1; w = $6 }
      }
      END { if (id != "") { s = w - min; print id, (s > 0 ? s : 0) } }'
}

target="${1:-${TMUX_PANE:-}}"
[[ "$target" =~ ^%[0-9]+$ ]] || die "pane id が不正です: '$target'"
[[ "$MIN_COLS" =~ ^[0-9]+$ ]] || die "EDITPROMPT_SIDE_MIN_COLS が不正です: '$MIN_COLS'"
command -v editprompt >/dev/null 2>&1 || die "editprompt が見つかりません"

window=$(pane_fmt '#{window_id}') || die "pane $target が見つかりません"
# window id はあとでシェルの文字列に埋め込むため、形式を検証しておく
[[ "$window" =~ ^@[0-9]+$ ]] || die "window id が不正です: '$window'"

# 同じウィンドウで既に開いていれば、新しく作らずにそこへ移動する
existing=$(tmux list-panes -t "$window" -F "#{pane_id} #{$MARK}" | awk '$2 == 1 { print $1; exit }')
if [ -n "$existing" ]; then
  tmux select-pane -t "$existing"
  exit 0
fi

# zoom 中は隣の pane の位置が取れないため、先に解除する (復元時のレイアウトは zoom 前のもの)
if [ "$(pane_fmt '#{window_zoomed_flag}')" = 1 ]; then
  tmux resize-pane -Z -t "$target"
fi

layout=$(pane_fmt '#{window_layout}')
# レイアウト文字列もシェルの文字列に埋め込むため、tmux が使う文字だけで構成されているか検証する
# tmux 3.8 以降は JSON 形式 ({"V":2,"L":{...}})、それより前は 'csum,WxH,X,Y{...}' 形式になる。
# どちらも許可するが、シングルクォートや空白などシェルで意味を持つ文字は含めさせない
layout_re='^[][0-9a-fx,{}]+$'
layout_json_re='^\{"V":[0-9]+,[][0-9A-Za-z{}":,%]+$'
[[ "$layout" =~ $layout_re || "$layout" =~ $layout_json_re ]] || die "レイアウト文字列が不正です"
window_width=$(pane_fmt '#{window_width}')
read -r left right top bottom <<<"$(pane_fmt '#{pane_left} #{pane_right} #{pane_top} #{pane_bottom}')"

if [[ "$SIDE_WIDTH" =~ ^([0-9]+)%$ ]]; then
  side_width=$((window_width * BASH_REMATCH[1] / 100))
elif [[ "$SIDE_WIDTH" =~ ^[0-9]+$ ]]; then
  side_width=$SIDE_WIDTH
else
  die "EDITPROMPT_SIDE_WIDTH が不正です: '$SIDE_WIDTH'"
fi

# editprompt の pane と境界線の分 (side_width + 1) だけ Claude の pane を広げてから、その左側を分割する。
# 広げる幅は、隣接する pane の余裕が大きい側から順に確保する
need=$((side_width + 1))
read -r right_id right_slack <<<"$(neighbor_slack right)"
read -r left_id left_slack <<<"$(neighbor_slack left)"
right_slack=${right_slack:-0}
left_slack=${left_slack:-0}

grow_right() {
  local n=$((need < right_slack ? need : right_slack))
  [ "$n" -gt 0 ] || return 0
  tmux resize-pane -t "$target" -R "$n" && need=$((need - n))
}
grow_left() {
  local n=$((need < left_slack ? need : left_slack))
  [ "$n" -gt 0 ] || return 0
  # 左隣の pane の右の境界を左へ動かすと、Claude の pane が左へ広がる
  tmux resize-pane -t "$left_id" -L "$n" && need=$((need - n))
}
if [ "$right_slack" -ge "$left_slack" ]; then
  grow_right; grow_left
else
  grow_left; grow_right
fi

# 広げきれなかった分は Claude 側が縮む。ただし Claude にも最低幅を残し、残せなければ editprompt を細くする
cell_width=$(pane_fmt '#{pane_width}')
max_side=$((cell_width - 1 - MIN_COLS))
[ "$side_width" -le "$max_side" ] || side_width=$max_side
if [ "$side_width" -lt "$MIN_COLS" ]; then
  tmux select-layout -t "$window" "$layout" 2>/dev/null
  die "editprompt を開く幅が足りません"
fi

# レイアウト文字列は検証済み (シングルクォートを含まない) のため、シングルクォートで安全に埋め込める。
# kill-pane と select-layout を 1 回の tmux 呼び出しで続けて実行し、pane 数が元に戻った直後に復元する
pane_cmd="editprompt --editor nvim --target-pane $target; \
tmux kill-pane -t \"\$TMUX_PANE\" \\; select-layout -t $window '$layout' 2>/dev/null"

# -c はフォーマットとして展開されるため、パスの値ではなく #{pane_current_path} を渡して tmux に 1 回だけ展開させる
side=$(tmux split-window -hb -l "$side_width" -t "$target" -c '#{pane_current_path}' \
  -e "EDITPROMPT_TARGET_PANE=$target" -P -F '#{pane_id}' "$pane_cmd") || {
  tmux select-layout -t "$window" "$layout" 2>/dev/null
  die "pane を作成できませんでした"
}
tmux set-option -p -t "$side" "$MARK" 1
