FROM rust:1.95.0-alpine AS build
RUN apk add --no-cache build-base
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY src ./src
RUN cargo build --release --locked

FROM scratch
COPY --from=build /src/target/release/prospero-relay-quic /prospero-relay-quic
USER 1000:1000
EXPOSE 8443/udp
ENTRYPOINT ["/prospero-relay-quic"]
