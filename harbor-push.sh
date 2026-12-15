#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# 把 nextcloud chart 打包并推送到 Harbor 的 OCI Helm 仓库（Harbor >= 2.0，2.8+ 只支持 OCI）
#
# 用法：
#   HARBOR=harbor.example.com PROJECT=charts \
#   HARBOR_USER='robot$ci' HARBOR_PASS='<token>' ./harbor-push.sh
#
# 环境变量：
#   HARBOR        必填，Harbor 地址（不带 https://）
#   PROJECT       仓库项目名，默认 charts
#   HARBOR_USER   机器人账号 / 用户名；SKIP_LOGIN=1 时可不填
#   HARBOR_PASS   密码或 token
#   SKIP_LOGIN    1 = 复用已有 helm registry login 凭据，默认 0
#   INSECURE      1 = 跳过 TLS 校验（自签证书时用），默认 0
#   BUMP          1 = 打包前把 Chart.yaml 的 patch 版本号 +1，默认 0
#   DRY_RUN       1 = 只打印命令不执行
#   CHART_DIR     chart 目录，默认脚本所在目录
#   DIST          产物目录，默认 <CHART_DIR>/dist
# -----------------------------------------------------------------------------
set -euo pipefail

CHART_DIR="${CHART_DIR:-$(cd "$(dirname "$0")" && pwd)}"
DIST="${DIST:-${CHART_DIR}/dist}"
HELM="${HELM:-helm}"
HARBOR="${HARBOR:-}"
PROJECT="${PROJECT:-charts}"
HARBOR_USER="${HARBOR_USER:-}"
HARBOR_PASS="${HARBOR_PASS:-}"
SKIP_LOGIN="${SKIP_LOGIN:-0}"
INSECURE="${INSECURE:-0}"
BUMP="${BUMP:-0}"
DRY_RUN="${DRY_RUN:-0}"

[ -n "$HARBOR" ] || { echo "错误：需要设置 HARBOR，例如 HARBOR=harbor.example.com" >&2; exit 1; }

flags=()
[ "$INSECURE" = "1" ] && flags+=(--insecure-skip-tls-verify)

run() {
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry-run] %s\n' "$*"
  else
    "$@"
  fi
}

chart_field() {
  awk -v key="$1" '$1 == key":" { print $2; exit }' "${CHART_DIR}/Chart.yaml"
}

name="$(chart_field name)"
version="$(chart_field version)"
[ -n "$name" ] && [ -n "$version" ] || { echo "错误：无法从 ${CHART_DIR}/Chart.yaml 读取 name/version" >&2; exit 1; }

if [ "$BUMP" = "1" ]; then
  new_version="$(printf '%s' "$version" | awk -F. '{ printf "%d.%d.%d", $1, $2, $3 + 1 }')"
  echo "==> 版本自增 ${version} -> ${new_version}"
  sed "s/^version:.*/version: ${new_version}/" "${CHART_DIR}/Chart.yaml" > "${CHART_DIR}/Chart.yaml.tmp"
  mv "${CHART_DIR}/Chart.yaml.tmp" "${CHART_DIR}/Chart.yaml"
  version="$new_version"
fi

if [ "$SKIP_LOGIN" != "1" ]; then
  if [ -z "$HARBOR_USER" ] || [ -z "$HARBOR_PASS" ]; then
    echo "错误：需要 HARBOR_USER / HARBOR_PASS；已登录过可设 SKIP_LOGIN=1" >&2
    exit 1
  fi
  echo "==> 登录 ${HARBOR}"
  run "$HELM" registry login "$HARBOR" -u "$HARBOR_USER" -p "$HARBOR_PASS" ${flags[@]+"${flags[@]}"}
fi

echo "==> 校验 chart：${name} ${version}"
run "$HELM" lint "$CHART_DIR"

run mkdir -p "$DIST"
echo "==> 打包到 ${DIST}"
run "$HELM" package "$CHART_DIR" -d "$DIST"

package="${DIST}/${name}-${version}.tgz"
echo "==> 推送 ${package} -> oci://${HARBOR}/${PROJECT}"
run "$HELM" push "$package" "oci://${HARBOR}/${PROJECT}" ${flags[@]+"${flags[@]}"}

tls_flag=""
[ "$INSECURE" = "1" ] && tls_flag=" --insecure-skip-tls-verify"

cat <<EOF

完成。安装命令：

  helm install nextcloud oci://${HARBOR}/${PROJECT}/${name} \\
    --version ${version} -n nextcloud --create-namespace${tls_flag}

拉取校验：

  helm pull oci://${HARBOR}/${PROJECT}/${name} --version ${version} -d ./tmp${tls_flag}
EOF
