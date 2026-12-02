#!/bin/bash
# isra tests (macOS, Xcode). Same steps on this Mac and in the "isra - testar e compilar" Action.
#
#   isra/ci-test.sh            everything below
#   isra/ci-test.sh packages   only the Swift packages (no simulator)
#   isra/ci-test.sh app        only the app: simulator build + MC1Tests isra suites
#
# 1. MeshCore package: the whole suite (upstream's protocol tests plus the isra ones).
# 2. MC1Services package: the isra suites (upstream's whole suite can stall; it runs in
#    upstream's own CI).
# 3. The app, generated from isra.yml, built for the simulator, and the MC1Tests isra
#    suites run one at a time on an iPhone simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
DD=isra/build/dd
WHAT="${1:-all}"

# A suite that fails is run once more, as upstream's own CI does: some of upstream's
# tests race on timing (e.g. 350 frames pushed at once into a 100-event buffer) and
# can fail on a slow shared runner. Failing twice is a real failure and stops here;
# passing the second time leaves a warning in the log.
twice() {
  local name=$1; shift
  if "$@"; then return 0; fi
  echo "::warning::$name falhou à primeira; a repetir uma vez (testes do autor sensíveis a tempos)"
  "$@" || { echo "::error::$name falhou duas vezes"; return 1; }
  echo "::warning::$name passou à segunda: instabilidade de tempos, não um erro"
}

packages() {
  echo "::group::MeshCore (todos os testes)"
  twice "MeshCore" swift test --package-path MeshCore --no-parallel
  echo "::endgroup::"
  echo "::group::MC1Services (testes isra)"
  twice "MC1Services isra" swift test --package-path MC1Services --no-parallel --filter Isra
  echo "::endgroup::"
}

app() {
  echo "::group::Gerar o projeto"
  isra/build.sh generate
  echo "::endgroup::"
  SIM=$(xcrun simctl list devices available -j | python3 -I -c "
import json,sys
d=json.load(sys.stdin)['devices']
best=None
for rt,devs in d.items():
    if 'iOS' not in rt: continue
    for x in devs:
        if x['name'].startswith('iPhone'):
            v=tuple(int(p) for p in rt.rsplit('iOS-',1)[-1].split('-') if p.isdigit())
            if best is None or v>best[0]: best=(v,x['udid'],x['name'])
print(best[1] if best else '')")
  [ -n "$SIM" ] || { echo "sem simulador de iPhone"; exit 1; }
  echo "simulador: $SIM"
  SUITES=$(grep -hoE '^struct (Isra[A-Za-z]+Tests)' MC1Tests/Isra/*.swift | awk '{print $2}')
  [ -n "$SUITES" ] || { echo "sem suites isra em MC1Tests/Isra"; exit 1; }
  echo "::group::Compilar a app e os testes"
  xcodebuild build-for-testing -project MC1.xcodeproj -scheme MC1 -configuration Debug \
    -destination "id=$SIM" -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO -quiet
  echo "::endgroup::"
  LOG=$(mktemp)
  for s in $SUITES; do
    xcodebuild test-without-building -project MC1.xcodeproj -scheme MC1 -configuration Debug \
      -destination "id=$SIM" -derivedDataPath "$DD" -only-testing:"MC1Tests/$s" > "$LOG" 2>&1 \
      || { cat "$LOG"; echo "MC1Tests/$s falhou"; exit 1; }
    # a suite name that matches nothing runs zero tests and "succeeds": refuse that
    grep -E 'Test run with [1-9][0-9]* tests? .*passed' "$LOG" | sed "s|^|MC1Tests/$s: |" \
      || { cat "$LOG"; echo "MC1Tests/$s: nenhum teste correu"; exit 1; }
  done
  rm -f "$LOG"
}

case "$WHAT" in
  all) packages; app ;;
  packages) packages ;;
  app) app ;;
  *) sed -n '2,13p' "$0"; exit 1 ;;
esac
echo "isra: testes OK"
