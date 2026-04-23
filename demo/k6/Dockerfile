# k6 with MongoDB driver (transactions + UpdateOne). Build can take a few minutes.
FROM golang:1.23-bookworm AS builder
RUN apt-get update && apt-get install -y --no-install-recommends git \
  && rm -rf /var/lib/apt/lists/*
RUN go install go.k6.io/xk6/cmd/xk6@v0.13.4
WORKDIR /build
# Pin k6 minor; bump if xk6 build fails: https://github.com/GhMartingit/xk6-mongo
RUN xk6 build v0.55.0 --with github.com/GhMartingit/xk6-mongo --output /k6

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates \
  && rm -rf /var/lib/apt/lists/*
COPY --from=builder /k6 /usr/local/bin/k6
ENTRYPOINT ["/usr/local/bin/k6"]
