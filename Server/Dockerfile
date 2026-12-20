FROM --platform=$BUILDPLATFORM golang:1.27.5-alpine AS build
WORKDIR /source
COPY go.mod *.go ./
ARG TARGETARCH
RUN go test ./... && mkdir -p /data && touch /data/.keep && \
    CGO_ENABLED=0 GOOS=linux GOARCH=$TARGETARCH go build -trimpath -ldflags="-s -w" -o /bc-server .
FROM scratch
COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=build --chown=65532:65532 /data /data
COPY --from=build /bc-server /bc-server
USER 65532:65532
ENV BC_ADDR=0.0.0.0:8787 BC_DATA=/data
EXPOSE 8787
HEALTHCHECK --interval=30s --timeout=5s --start-period=5s CMD ["/bc-server","health"]
ENTRYPOINT ["/bc-server"]
