#!/bin/zsh
# Claude Code statusline for the Limit Meter widget.
# Saves Claude Code's status JSON (it includes "rate_limits") to ~/.claude/limit-meter.json;
# the widget reads the limits from there. Works on any Mac: no Python, no jq.
f="$HOME/.claude/limit-meter.json"
cat > "$f.tmp" && mv -f "$f.tmp" "$f"
# short status line: "5h 42 %  week 17 %" (Czech: "týden") when the numbers are present
week_label=week; defaults read -g AppleLanguages 2>/dev/null | sed -n 2p | grep -q '"\{0,1\}cs' && week_label=týden
five=$(grep -o '"five_hour"[^}]*' "$f" | grep -o '"used_percentage":[0-9.]*' | head -1 | cut -d: -f2)
week=$(grep -o '"seven_day"[^}]*' "$f" | grep -o '"used_percentage":[0-9.]*' | head -1 | cut -d: -f2)
if [[ -n $five ]]; then printf "5h %.0f %%  %s %.0f %%\n" "$five" "$week_label" "${week:-0}"; else echo "Limit Meter"; fi
