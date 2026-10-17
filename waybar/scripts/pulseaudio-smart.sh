#!/usr/bin/env bash
STATE_FILE="/tmp/waybar-audio-smart.state"
NOW=$(date +%s)

volume=$(pactl get-sink-volume @DEFAULT_SINK@ 2>/dev/null | grep -oE '[0-9]+%' | head -n1)
mute=$(pactl get-sink-mute @DEFAULT_SINK@ 2>/dev/null | awk '{print $2}')
vol_num=${volume//%/}
vol_num=${vol_num:-0}

default_sink=$(pactl get-default-sink 2>/dev/null)
sink_info=$(pactl -f json list sinks 2>/dev/null | jq -r --arg sink "$default_sink" '.[] | select(.name == $sink) | "\(.active_port) \(.properties["device.icon_name"])"' 2>/dev/null)

if [[ "$mute" == "yes" ]]; then
    icon="󰝟"
elif [[ "$sink_info" == *"bluetooth"* ]]; then
    icon="󰋋 "
elif [[ "$sink_info" == *"headset"* || "$sink_info" == *"headphone"* || "$sink_info" == *"Headphone"* ]]; then
    icon="󰋋"
elif [[ "$sink_info" == *"HDMI"* || "$sink_info" == *"DisplayPort"* ]]; then
    icon="󰡁"
else
    if (( vol_num <= 33 )); then
        icon="󰕿"
    elif (( vol_num <= 66 )); then
        icon="󰖀"
    else
        icon="󰕾"
    fi
fi

current_value="${volume}_${mute}_${icon}"
detail="$volume"

previous_value=""
last_change=0
[[ -f "$STATE_FILE" ]] && IFS='|' read -r previous_value last_change < "$STATE_FILE"

[[ "$current_value" != "$previous_value" ]] && last_change=$NOW
printf '%s|%s\n' "$current_value" "$last_change" > "$STATE_FILE"

if (( NOW - last_change <= 1 )); then
    printf '{"text":"%s  %s","class":"expanded","tooltip":"󰕾  %s"}\n' "$icon" "$detail" "$detail"
else
    printf '{"text":"%s","class":"collapsed","tooltip":"󰕾  %s"}\n' "$icon" "$detail"
fi
