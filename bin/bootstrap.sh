#!/bin/bash
# EC2 user_data (Amazon Linux 2023)
# 実行ログ: /var/log/cloud-init-output.log
set -euo pipefail

OTELCOL_VERSION="0.166.0"

export HOME="${HOME:-/root}"  

# --- OpenTelemetry Collector ---
case "$(uname -m)" in
  x86_64)  ARCH="amd64" ;;
  aarch64) ARCH="arm64" ;;
esac

dnf install -y "https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/v${OTELCOL_VERSION}/otelcol-contrib_${OTELCOL_VERSION}_linux_${ARCH}.rpm"

# 出力先の CloudWatch Logs ロググループは Terraform (tf/modules/private/main.tf) で作成する。
# 名前を変える場合は両方を揃えること。リージョンは EC2 のメタデータから自動検出される。
cat > /etc/otelcol-contrib/config.yaml <<'YAML'
extensions:
  health_check:
    endpoint: 0.0.0.0:13133
  # X-Ray の OTLP traces エンドポイントは SigV4 署名が必須。region は Terraform が置換する (__REGION__)
  sigv4auth/xray:
    region: __REGION__
    service: xray

receivers:
  otlp:
    protocols:
      http:
        endpoint: 0.0.0.0:4318

processors:
  transform/claude_agentcore:
    error_mode: ignore
    trace_statements:

      # Agent Spanのユーザープロンプト変換
      - context: span
        statements:
          - set(attributes["gen_ai.task.input"], attributes["user_prompt"]) where scope.name == "com.anthropic.claude_code.tracing" and attributes["gen_ai.operation.name"] == "invoke_agent" and attributes["user_prompt"] != nil

      # Tool Spanの実行結果変換
      - context: spanevent
        statements:
          - set(span.attributes["gen_ai.tool.call.result"], String(attributes["output"])) where span.attributes["gen_ai.operation.name"] == "execute_tool" and name == "tool.output" and attributes["output"] != nil

      # Tool Spanの実行引数変換
      - context: spanevent
        statements:
          - set(span.attributes["gen_ai.tool.call.arguments"], String(attributes["input"])) where span.attributes["gen_ai.operation.name"] == "execute_tool" and name == "tool.input" and attributes["input"] != nil

      # Instrumentation Scopeの変換
      - context: scope
        statements:
          - set(name, "opentelemetry.instrumentation.claude_code") where name == "com.anthropic.claude_code.tracing"

exporters:
  # ログ (イベント) -> CloudWatch Logs
  # endpoint は Terraform が logs VPC エンドポイントの DNS 名に置換する (__LOGS_VPCE_ENDPOINT__)
  awscloudwatchlogs:
    endpoint: __LOGS_VPCE_ENDPOINT__
    log_group_name: /claude-code/otel/events
    log_stream_name: collector
  # トレース -> X-Ray OTLP traces エンドポイント (https://xray.<region>.amazonaws.com/v1/traces)
  # endpoint は Terraform が xray VPC エンドポイントの DNS 名 + /v1/traces に置換する (__XRAY_VPCE_ENDPOINT__)
  otlphttp/aws_traces:
    traces_endpoint: __XRAY_VPCE_ENDPOINT__
    auth:
      authenticator: sigv4auth/xray
  debug/traces:
    verbosity: detailed

service:
  extensions: [health_check, sigv4auth/xray]
  pipelines:
    logs:
      receivers: [otlp]
      exporters: [awscloudwatchlogs]
    traces:
      receivers: [otlp]
      processors: [transform/claude_agentcore]
      exporters: [debug/traces, otlphttp/aws_traces]
YAML

# rpm インストール時に既定設定で起動済みのため restart で設定を反映する
systemctl enable otelcol-contrib
systemctl restart otelcol-contrib
