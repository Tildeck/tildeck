# Toolchain images for the workflow scripts and CI, pinned by digest.
#
# This file is never built. scripts/lib/common.sh reads the FROM lines by
# stage name, so every script and CI job runs the exact same image. It is a
# Dockerfile so Dependabot keeps the tags and digests current.
#
# The server's own build images (Node, Python, uv) are pinned in
# server/Dockerfile, and PostgreSQL in the Compose files.

# Flutter with the Android SDK: analyze, test, golden images, Android builds.
FROM ghcr.io/cirruslabs/flutter:3.44.0@sha256:46691e311715845de03a3ba4753a475476936805b29431b1f00f1816981033f8 AS flutter

# Go for the SQL Server driver (app/packages/tildeck_mssql). flutter_run gives
# the Flutter container its /usr/local/go, and the Windows build installs the
# same version.
FROM golang:1.27.5-alpine3.24@sha256:73ccbb50bd7aee45389a12248d61e76f144a841429551fd6208201b535b09868 AS golang

# Generates the Dart API client from server/openapi.json.
FROM openapitools/openapi-generator-cli:v7.28.0@sha256:249e571fca62e542534772bbc20a9f9f76bccedd3632c865a9c12a0450cbfb30 AS openapi-generator

# Shell lint and format for scripts/.
FROM koalaman/shellcheck:v0.12.0@sha256:58f379f5dc85dd049c9795f66706745f7cf9c8638f5149f4a5b87c0d42de4149 AS shellcheck
FROM mvdan/shfmt:v3.15.0@sha256:4c931dbe323812524e4ca7bd8d845eca0733067ad89123d518d2a4aa5c886a25 AS shfmt

# Lints the GitHub Actions workflows (and the shell inside them).
FROM rhysd/actionlint:1.7.12@sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667 AS actionlint

# Plain Python for the stdlib-only repository guards (scripts/check-text.py).
# The server's own Python is pinned separately in server/Dockerfile.
FROM python:3.15-slim@sha256:08a4c22c92b79ec821a7ad49768480039ee5b7accac3955228e75366e30abc8e AS python

# A throwaway OpenSSH server the client's SSH tests connect to.
FROM linuxserver/openssh-server:10.3_p1-r1-ls237@sha256:946fa26105e0ec212fdf821b9ddc59aab65f2c2d07c02b25ff0f5001fc332ff0 AS openssh

# Makes the one-time key files the client's key import tests read
# (scripts/verify.sh): puttygen from putty-tools, installed at run time,
# which must be release 0.83.
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS keygen

# A throwaway Telnet server (BusyBox telnetd) the client's Telnet tests use.
FROM busybox:1.38@sha256:850f8d5ddea5167d5818f023fbbf809d9dcffc9d3c844e597e26b27b401ab7d5 AS telnet

# The throwaway databases for server tests: the oldest PostgreSQL version the
# server supports, and the same image as the Compose files.
FROM postgres:16@sha256:ce81150802644ddfac1db4da9e63be6f2a3818aa6ee98a7a28838aeea65dc37a AS postgres-oldest
FROM postgres:18@sha256:74935e72241653ca55e0414067e6d8763aceb8a810eb51b452253ec3dcfc4336 AS postgres

# The other throwaway databases that the client's database tests open.
FROM mysql:26.10@sha256:fc2e8fbc84d4faa389a761fa6033df1b4a40b21b4dc50b69eb5c2a8b0ac8adc3 AS mysql
FROM mariadb:11.8@sha256:2b25eed044d8a905fc485627cd479a424b44561ae5f5a39b63cc3e89edbb20d8 AS mariadb
FROM mcr.microsoft.com/mssql/server:2022-CU27-ubuntu-22.04@sha256:4402d880dd4c34bfa7d8705e56a86cd6c88da80a1f6bbbe741f999e76264a090 AS mssql
