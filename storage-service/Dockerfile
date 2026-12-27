FROM --platform=$BUILDPLATFORM golang:1.27-alpine AS build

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
COPY --from=build /pluteus-storage /pluteus-storage

USER 1000:1000
VOLUME /state

ENTRYPOINT ["/pluteus-storage"]
