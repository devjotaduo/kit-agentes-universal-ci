#!/usr/bin/env bash
set -euo pipefail

mode=${1:?modo: par, frio, cache ou quente}
image=${BENCH_IMAGE:?use imagem pública fixada por digest}
output=${BENCH_OUTPUT:-metricas.json}
expected="$(printf 'ponte-kit-v1' | sha256sum | cut -d ' ' -f 1)"
[[ "$image" =~ ^[^[:space:]@]+@sha256:[a-f0-9]{64}$ ]]
case "$mode" in par|frio|cache|quente) ;; *) exit 2 ;; esac

script='process.stdout.write(require("node:crypto").createHash("sha256").update("ponte-kit-v1").digest("hex"))'
opts=(--pull=never --network=none --read-only --user=1000:1000 --cap-drop=ALL --security-opt=no-new-privileges)
runner=''
trap 'if [[ -n "$runner" ]]; then docker rm -f "$runner" >/dev/null; fi' EXIT

timestamp() { date +%s%3N; }
present() { docker image inspect "$image" >/dev/null 2>&1; }

pull_ms=0
setup_ms=0
all="$(timestamp)"
if [[ "$mode" == frio ]]; then
  if present; then echo "Cache frio inválido: imagem presente" >&2; exit 1; fi
  initial_hit=false
  t="$(timestamp)"
  docker pull --platform linux/amd64 "$image" >&2
  pull_ms=$(( $(timestamp) - t ))
else
  present || { echo "Pré-condição de cache ausente" >&2; exit 1; }
  initial_hit=true
fi

image_id="$(docker image inspect "$image" --format '{{.Id}}')"
platform="$(docker image inspect "$image" --format '{{.Os}}/{{.Architecture}}')"
[[ "$platform" == linux/amd64 ]]

cache_exec() {
  t="$(timestamp)"
  actual="$(docker run --rm "${opts[@]}" "$image" node -e "$script")"
  cache_ms=$(( $(timestamp) - t ))
  [[ "$actual" == "$expected" ]]
}
warm_exec() {
  t="$(timestamp)"
  runner="$(docker run -d "${opts[@]}" "$image" node -e 'setInterval(() => {}, 1000)')"
  setup_ms=$(( $(timestamp) - t ))
  t="$(timestamp)"
  actual="$(docker exec "$runner" node -e "$script")"
  warm_ms=$(( $(timestamp) - t ))
  [[ "$actual" == "$expected" ]]
}

cache_ms=null
warm_ms=null
case "$mode" in
  frio|cache) cache_exec ;;
  quente) warm_exec ;;
  par)
    if (( ${BENCH_TRIAL:-1} % 2 )); then cache_exec; warm_exec
    else warm_exec; cache_exec; fi ;;
esac
total_ms=$(( $(timestamp) - all ))
jq -n --arg mode "$mode" --arg ref "$image" --arg imageId "$image_id" \
  --arg platform "$platform" --arg result "$expected" --arg sha "${GITHUB_SHA:-local}" \
  --arg run "${GITHUB_RUN_ID:-local}" --arg attempt "${GITHUB_RUN_ATTEMPT:-1}" \
  --arg correlation "${BENCH_CORRELATION:-local}" \
  --argjson initialHit "$initial_hit" --argjson pullMs "$pull_ms" --argjson warmSetupMs "$setup_ms" \
  --argjson cachedExecMs "$cache_ms" --argjson warmExecMs "$warm_ms" --argjson totalMs "$total_ms" \
  '{schema:1,mode:$mode,ref:$ref,imageId:$imageId,platform:$platform,result:$result,workflowSha:$sha,run:$run,attempt:$attempt,correlation:$correlation,initialHit:$initialHit,pullMs:$pullMs,warmSetupMs:$warmSetupMs,cachedExecMs:$cachedExecMs,warmExecMs:$warmExecMs,totalMs:$totalMs}' > "$output"
sha256sum "$output"
