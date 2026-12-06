{ pkgs }:
pkgs.runCommand "senpi-plugin" { } ''
  set -euo pipefail
  plugin_src="${pkgs.omo-ai}/lib/node_modules/omo-ai/plugin"
  mkdir -p $out
  cp -r "$plugin_src"/. $out/
  chmod -R u+w $out
  cp ${./tcp-bridge.js} $out/extensions/tcp-bridge.js
  chmod u+w $out/extensions/tcp-bridge.js
  if ${pkgs.jq}/bin/jq -e '.core.extensions | index("./extensions/tcp-bridge.js")' $out/daemon-launch-spec.json >/dev/null 2>&1; then
    :
  else
    ${pkgs.jq}/bin/jq '.core.extensions += ["./extensions/tcp-bridge.js"]' \
      $out/daemon-launch-spec.json > $out/daemon-launch-spec.json.tmp
    mv $out/daemon-launch-spec.json.tmp $out/daemon-launch-spec.json
  fi
''
