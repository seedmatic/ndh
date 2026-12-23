set -euo pipefail

bridges() { ifconfig -l | tr ' ' '\n' | sed -n '/^bridge/p' | sort; }

before=$(bridges)
rm -f @socket@
@socketVmnet@ --vmnet-mode=host --vmnet-network-identifier=@networkId@ @socket@ &
daemon=$!
trap 'kill $daemon 2>/dev/null || true' TERM INT

bridge=""
for _ in $(seq 1 30); do
  bridge=$(comm -13 <(echo "$before") <(bridges) | head -1)
  [[ -n $bridge ]] && break
  kill -0 "$daemon" || exit 1
  sleep 1
done
[[ -n $bridge ]] || {
  echo "ndhrescue: no vmnet bridge appeared" >&2
  exit 1
}
ifconfig "$bridge" inet @serverIp@/24 alias
echo "ndhrescue: $bridge carries @serverIp@/24 (socket @socket@)"
wait "$daemon"
