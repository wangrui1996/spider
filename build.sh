#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION="${VERSION:-v0.1.0}"
BIN_DIR="$PROJECT_DIR/build/cmd"
IMAGE_DIR="${1:-$PROJECT_DIR/build/images}"

# 兼容旧命令 ./build.sh --docker 和 ./build.sh 输出目录 --docker。
if [[ $# -gt 2 || ( $# -eq 2 && ( "$1" == "--docker" || "$2" != "--docker" ) ) ]]; then
    echo "用法: $0 [镜像输出目录] [--docker]" >&2
    exit 1
fi
if [[ "$IMAGE_DIR" == "--docker" ]]; then
    IMAGE_DIR="$PROJECT_DIR/build/images"
fi
if [[ ! "$VERSION" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,115}$ ]]; then
    echo "ERROR: 非法镜像版本: $VERSION" >&2
    exit 1
fi

case "$(uname -m)" in
    x86_64|amd64) ;;
    *) echo "请在 x86-64 构建机执行。ARM64 设备请导入预构建镜像。" >&2; exit 1 ;;
esac

for tool in go docker; do
    command -v "$tool" >/dev/null || { echo "ERROR: 未找到 $tool" >&2; exit 1; }
done
docker info >/dev/null || { echo "ERROR: 无法连接 Docker Engine" >&2; exit 1; }
docker buildx version >/dev/null || { echo "ERROR: 需要 Docker Buildx" >&2; exit 1; }

mkdir -p -- "$BIN_DIR" "$IMAGE_DIR"
IMAGE_DIR="$(cd -- "$IMAGE_DIR" && pwd)"
cd "$PROJECT_DIR"
TMP_DIR="$(mktemp -d "$IMAGE_DIR/.build-XXXXXX")"
trap 'rm -rf -- "$TMP_DIR"' EXIT
mkdir -p "$TMP_DIR/spider/bin"

proxy_args=()
for proxy_var in HTTP_PROXY HTTPS_PROXY NO_PROXY; do
    if [[ -n "${!proxy_var:-}" ]]; then
        proxy_args+=(--build-arg "$proxy_var")
    fi
done

build_image() {
    local name="$1" arch="$2" suffix="$3" context="$4"
    local tag="$name:$VERSION-linux-$suffix"
    local archive="$name-$VERSION-linux-$suffix.tar"

    echo "==> Docker: $tag (linux/$arch)"
    docker buildx build --platform "linux/$arch" \
        --file "$PROJECT_DIR/docker/$name/Dockerfile" \
        --tag "$tag" "${proxy_args[@]}" \
        --output "type=docker,dest=$TMP_DIR/$archive" "$context"
    mv -f -- "$TMP_DIR/$archive" "$IMAGE_DIR/$archive"
    if [[ "$arch" == amd64 ]]; then
        docker load -i "$IMAGE_DIR/$archive"
    fi
}

for arch in amd64 arm64; do
    suffix="$arch"
    if [[ "$arch" == amd64 ]]; then
        suffix=x64
    fi
    for os in linux windows; do
        binary="$BIN_DIR/spider-$os-$suffix"
        if [[ "$os" == windows ]]; then
            binary+=".exe"
        fi
        echo "==> Go: $os/$arch -> $binary"
        CGO_ENABLED=0 GOOS="$os" GOARCH="$arch" go build -buildvcs=false -o "$binary" ./cmd
    done

    # spider Dockerfile 通过 COPY bin/spider 使用对应架构的 Linux 程序。
    cp -- "$BIN_DIR/spider-linux-$suffix" "$TMP_DIR/spider/bin/spider"
    build_image spider "$arch" "$suffix" "$TMP_DIR/spider"
    build_image netfilter "$arch" "$suffix" "$PROJECT_DIR/docker/netfilter"
done

echo "==> 构建完成。可执行文件: $BIN_DIR"
echo "==> Docker 镜像归档: $IMAGE_DIR"
