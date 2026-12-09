#!/bin/bash
# gamefiles.sh must validate the voice archive selected by Skyrim_Default.ini, while not treating a
# previously installed language's voice archive in baseline.tsv as a required file after a Steam language switch.
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/skyrimmt-gamefiles.XXXXXX"); trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "  FAIL $1 (got '$2', expected '$3')"; fi; }
H="$T/home"; G="$T/game"; BASE="$H/config/modkit/versions/$(basename "$G")/baseline.tsv"
mkdir -p "$G/Data" "$(dirname "$BASE")"
touch "$G/SkyrimSE.exe"
run() { ( export SKYRIM_HOME="$H" GAMEDIR="$G" BASE_GAMEDIR="$G"; "$ROOT/scripts/gamefiles.sh" status ); }

# A baseline recorded in English must not require English voices after Steam switches to Russian.
printf '[Archive]\nsResourceArchiveList2=Skyrim - Voices_ru0.bsa, Skyrim - Meshes0.bsa\n' > "$G/Skyrim_Default.ini"
printf 'Data/Skyrim - Voices_en0.bsa\tbaseline\nData/Skyrim - Meshes0.bsa\tbaseline\n' > "$BASE"
touch "$G/Data/Skyrim - Voices_ru0.bsa" "$G/Data/Skyrim - Meshes0.bsa"
check "old English voice archive is not required after language switch" "$(run)" ""

# The voice archive currently selected by Skyrim_Default.ini remains mandatory.
rm -f "$G/Data/Skyrim - Voices_ru0.bsa"
check "missing currently configured Russian voice archive is reported" "$(run)" "Skyrim - Voices_ru0.bsa"

# The same wildcard logic must work for all official language variants, without a hard-coded language list.
for lang in en de fr it es pl ru ja; do
  sed "s/Voices_[^,]*/Voices_${lang}0.bsa/" "$G/Skyrim_Default.ini" > "$G/Skyrim_Default.ini.tmp"
  mv "$G/Skyrim_Default.ini.tmp" "$G/Skyrim_Default.ini"
  touch "$G/Data/Skyrim - Voices_${lang}0.bsa"
  check "configured ${lang} voice archive is accepted" "$(run)" ""
  rm -f "$G/Data/Skyrim - Voices_${lang}0.bsa"
done

# Unrelated baseline archives remain mandatory.
printf '[Archive]\nsResourceArchiveList2=Skyrim - Voices_ru0.bsa, Skyrim - Meshes0.bsa\n' > "$G/Skyrim_Default.ini"
rm -f "$G/Data/Skyrim - Meshes0.bsa"
touch "$G/Data/Skyrim - Voices_ru0.bsa"
check "missing unrelated baseline archive is still reported" "$(run)" "Skyrim - Meshes0.bsa"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
