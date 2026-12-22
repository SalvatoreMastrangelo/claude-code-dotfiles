#!/bin/bash
# Claude Code status line: model │ context usage │ 5-hour rate-limit usage │ 7-day rate-limit usage
# Reads the session JSON from stdin (see https://code.claude.com/docs/en/statusline).
# The two bars stretch to fill the terminal; below MIN_BAR blocks each they are dropped.
# The weekly limit is shown as a bare percentage, never a bar, to keep it small.

MIN_BAR=5   # narrowest useful bar; anything smaller falls back to the compact form
MARGIN=4    # columns left free for Claude Code's own indentation around the row

# A /buddy pet sits to the right of the prompt and of this row, but COLUMNS still
# reports the whole terminal. Measured on Claude Code 2.1.356; on a terminal smaller
# than this the pet moves above the prompt and takes no columns.
BUDDY_COLS=14
BUDDY_MIN_COLUMNS=100
BUDDY_MIN_LINES=24
BUDDY_UNTIL=1799020800   # 2027-01-04 00:00 UTC: buddies leave the prompt after January 3

input=$(cat)

GRAY=$'\033[90m'; YELLOW=$'\033[33m'; RED=$'\033[31m'; DIM=$'\033[2m'; RST=$'\033[0m'

# "-" marks an absent value: rate_limits only appears after the first API
# response (and each window can be missing on its own), and context percentage
# can be null early in a session.
#
# The last field says whether an auto-compact window is in effect. Since Claude
# Code 2.1.336, used_percentage counts against that window (400K on most 1M
# models) instead of the model's full context window. The JSON has no field for
# it, so it is inferred: used_percentage is round(total_input_tokens * 100 /
# window), and when the same tokens over context_window_size fall below that
# rounding range, the window must be smaller than the context window. Auto-compact
# off, or a window as large as the context window, gives 0.
IFS=$'\t' read -r MODEL CTX FIVE RESETS_AT WEEK AUTOCOMPACT < <(jq -r '[
  (.model.display_name // "?"),
  (.context_window.used_percentage // 0 | floor),
  (.rate_limits.five_hour.used_percentage | if . == null then "-" else floor end),
  (.rate_limits.five_hour.resets_at // "-"),
  (.rate_limits.seven_day.used_percentage | if . == null then "-" else floor end),
  (.context_window as $c
   | if $c.used_percentage != null and ($c.context_window_size // 0) > 0
        and ($c.total_input_tokens // 0) > 0
        and $c.total_input_tokens * 200 < (2 * $c.used_percentage - 1) * $c.context_window_size
     then 1 else 0 end)
] | @tsv' <<<"$input" 2>/dev/null)
MODEL=${MODEL:-?}; CTX=${CTX:-0}; FIVE=${FIVE:--}; RESETS_AT=${RESETS_AT:--}; WEEK=${WEEK:--}

# ctx warning thresholds (yellow, red). Against an auto-compact window, compaction
# only runs at about 92% of it, so the warnings sit just before that. Against the
# full context window they stay early: a filling window is worth acting on sooner.
if [[ ${AUTOCOMPACT:-0} == 1 ]]; then
  CTX_YELLOW=80; CTX_RED=90
else
  CTX_YELLOW=50; CTX_RED=70
fi

# tint PCT [YELLOW_AT RED_AT] -> yellow from YELLOW_AT, red from RED_AT; empty
# below that (gray bar, plain number). Defaults to 75/90, the rate limits' thresholds.
tint() {
  if (( $1 >= ${3:-90} )); then printf '%s' "$RED"
  elif (( $1 >= ${2:-75} )); then printf '%s' "$YELLOW"; fi
}

# meter PCT WIDTH [YELLOW_AT RED_AT] -> "▓▓░░░░ 12%", or just "12%" when WIDTH is 0
meter() {
  local pct=$1 width=$2 color filled full empty
  color=$(tint "$pct" "${@:3}")
  if (( width > 0 )); then
    (( filled = pct > 100 ? width : pct * width / 100 ))
    printf -v full '%*s' "$filled" ''
    printf -v empty '%*s' "$(( width - filled ))" ''
    printf '%s%s%s%s ' "${color:-$GRAY}" "${full// /▓}" "${empty// /░}" "$RST"
  fi
  printf '%s%d%%%s' "$color" "$pct" "$RST"
}

# clock EPOCH -> HH:MM. GNU date takes "-d @epoch", BSD/macOS date takes "-r epoch"
clock() {
  case $OSTYPE in
    darwin*|*bsd*) date -r "$1" +%H:%M ;;
    *)             date -d "@$1" +%H:%M ;;
  esac 2>/dev/null
}

# buddy_beside_prompt -> succeeds when a pet is taking columns from this row. The
# session JSON does not mention it, so this reads the file /buddy keeps its choice
# in: "none" means turned off, and with no choice saved a hatched buddy still shows.
buddy_beside_prompt() {
  (( ${COLUMNS:-80} >= BUDDY_MIN_COLUMNS && ${LINES:-0} >= BUDDY_MIN_LINES )) || return 1
  (( $(date +%s) < BUDDY_UNTIL )) || return 1
  jq -e 'any(.accounts[]?; if .active then .active != "none" else (.hatches // {}) != {} end)' \
    "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/cc-plugin-buddy/buddies.json" >/dev/null 2>&1
}

RESET_TIME=""
[[ $FIVE != "-" && $RESETS_AT != "-" ]] && RESET_TIME=$(clock "$RESETS_AT")

# Visible length of the bar-less line, counted by hand so it does not depend
# on the locale: "MODEL │ ctx NN% │ 5h NN% ↻ HH:MM │ 7d NN%", with "--" in
# place of a missing 5h or 7d value
bars=1
len=$(( ${#MODEL} + 3 + 4 + ${#CTX} + 1 + 3 + 3 ))
if [[ $FIVE == "-" ]]; then
  (( len += 2 ))
else
  bars=2
  (( len += ${#FIVE} + 1 ))
  [[ -n $RESET_TIME ]] && (( len += 3 + ${#RESET_TIME} ))
fi
(( len += 3 + 3 ))
if [[ $WEEK == "-" ]]; then
  (( len += 2 ))
else
  (( len += ${#WEEK} + 1 ))
fi

# Split what is left of the row between the bars (each costs its width + a space)
avail=$(( ${COLUMNS:-80} - MARGIN - len ))
buddy_beside_prompt && (( avail -= BUDDY_COLS ))
width=$(( avail / bars - 1 ))
if (( width < MIN_BAR )); then
  width=0
  (( avail < 0 )) && RESET_TIME=""   # too narrow even without bars: drop the reset time
fi

SEP=" ${DIM}│${RST} "
if [[ $FIVE == "-" ]]; then
  five_part="5h ${DIM}--${RST}"
else
  five_part="5h $(meter "$FIVE" "$width")"
  [[ -n $RESET_TIME ]] && five_part+=" ${DIM}↻ ${RESET_TIME}${RST}"
fi
if [[ $WEEK == "-" ]]; then
  week_part="7d ${DIM}--${RST}"
else
  week_part="7d $(meter "$WEEK" 0)"   # width 0: percentage only
fi

printf '%s%sctx %s%s%s%s%s\n' "$MODEL" "$SEP" "$(meter "$CTX" "$width" "$CTX_YELLOW" "$CTX_RED")" "$SEP" "$five_part" "$SEP" "$week_part"
