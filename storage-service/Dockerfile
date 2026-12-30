FROM --platform=$BUILDPLATFORM tonistiigi/xx:1.6.1@sha256:923441d7c25f1e2eb5789f82d987693c47b8ed987c4ab3b075d6ed2b5d6779a3 AS xx

FROM --platform=$BUILDPLATFORM alpine:3.23 AS ffmpeg

COPY --from=xx / /
RUN apk add --no-cache clang lld llvm make pkgconf xz

ADD --checksum=sha256:8155bdaf6640bfcec206d543a152832d1737a225eb64edf7d9e4f912f0f04bac \
    https://ffmpeg.org/releases/ffmpeg-8.1.4.tar.xz /ffmpeg.tar.xz
RUN mkdir /src && tar -xf /ffmpeg.tar.xz -C /src --strip-components=1

ARG TARGETPLATFORM
RUN xx-apk add --no-cache gcc musl-dev linux-headers

WORKDIR /src
RUN ./configure \
      --cc=xx-clang --host-cc=clang --ar=llvm-ar --ranlib=llvm-ranlib --nm=llvm-nm --strip=llvm-strip \
      --enable-cross-compile --target-os=linux --arch="$(xx-info march)" \
      --extra-ldflags=-static --enable-static --disable-shared \
      --disable-everything --disable-autodetect --disable-asm --disable-doc --disable-debug \
      --disable-network --disable-ffprobe --disable-ffplay --enable-ffmpeg \
      --enable-protocol=fd,file \
      --enable-demuxer=matroska,mov,avi,mpegps,mpegts,asf,flv,ogg,rm,mxf,wtv,dv \
      --enable-muxer=matroska,mov,mp4 \
      --enable-parser=aac,aac_latm,ac3,cook,dca,flac,mlp,mpegaudio,opus,sipr,vorbis \
      --enable-decoder=aac,aac_latm,ac3,dca,eac3,mlp,mp2,mp3,pcm_bluray,pcm_dvd,truehd,wmapro,wmav1,wmav2 \
      --enable-bsf=aac_adtstoasc \
    && make -j"$(nproc)" ffmpeg \
    && xx-verify --static ffmpeg

FROM --platform=$BUILDPLATFORM golang:1.27-alpine AS build

RUN apk add --no-cache ffmpeg

WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download

COPY *.go ./
RUN test -z "$(gofmt -l .)" && go vet ./... && go test ./...

ARG TARGETOS TARGETARCH TARGETVARIANT VERSION=development
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH GOARM=${TARGETVARIANT#v} \
    go build -trimpath -ldflags "-s -w -X main.version=$VERSION" -o /pluteus-storage .
RUN mkdir -p /empty/library && install -d -m 1777 /empty/state

FROM scratch

COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/
COPY --from=build /empty/ /
COPY --from=ffmpeg /src/ffmpeg /ffmpeg
COPY --from=build /pluteus-storage /pluteus-storage

USER 1000:1000
VOLUME /state

ENTRYPOINT ["/pluteus-storage"]
