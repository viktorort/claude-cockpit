#!/bin/bash
# Statusline nur für ClaudeCockpit: legt die Daten ab und zeigt selbst nichts an.
# Jeder Tab schreibt in seine eigene Datei. Eine gemeinsame Datei würde alle fünf Sekunden von einem anderen Tab überschrieben.
dir="$HOME/Library/Application Support/ClaudeCockpit"
name="usage.json"
if [ -n "$COCKPIT_TAB" ]; then
    dir="$dir/tabs"
    name="$COCKPIT_TAB.json"
fi
mkdir -p "$dir"
# Eigene Zwischendatei je Aufruf, damit die App nie eine halb geschriebene Datei liest.
tmp="$dir/$name.$$.tmp"
cat > "$tmp" && mv "$tmp" "$dir/$name"
