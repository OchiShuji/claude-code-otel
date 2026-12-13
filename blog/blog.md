# OTelでClaude Codeの監視基盤を作ってみた

## はじめに

こんにちは。情報基盤部の越智です。この記事は2026アドベントカレンダー XX日目の記事です。

今回は、Claude Codeに組み込まれているOpenTelemetry Exporterの機能を利用して、Claude Codeの挙動監視をどのように行うことができるのかを試してみました。
(毎年のことながら時間が全く取れなかったので、業務時間外に動かせる自前の環境を使っています。)

社内ではClaude Codeの展開が進んでいます。

エージェントを安全に使う上で、ハーネスをはじめとした、意図せぬ挙動を未然に防ぐ予防的統制の考え方は一定浸透してきていると感じます。
一方で、エージェントの挙動をどう監視するかという発見的統制の環境は発展途上だな、と感じたのがこの記事を書いたきっかけです。


## この記事を読んで欲しい方

* 開発業務やBAUでClaude Codeを利用している方
* AIエージェントのオブザーバビリティやセキュリティに興味・関心のある方

## Claude CodeのOpenTelemery(OTel)設定について

Claude CodeにはOpenTelemetry(OTel) によるテレメトリ収集機能があります。環境変数、またはsettings.jsonに変数を定義することで設定を行うことができます。

https://code.claude.com/docs/ja/monitoring-usage

以下は上記のドキュメントで紹介されている設定例です。`CLAUDE_CODE_ENABLE_TELEMETRY`を`1`に設定するとOTelでのテレメトリ収集が行われます。`OTEL_EXPORTER_OTLP_ENDPOINT`にテレメトリの送信先（各種オブザーバビリティ製品が公開するOTelエンドポイント）を指定します。

```json
{
  "env": {
    "CLAUDE_CODE_ENABLE_TELEMETRY": "1",
    "OTEL_METRICS_EXPORTER": "otlp",
    "OTEL_LOGS_EXPORTER": "otlp",
    "OTEL_EXPORTER_OTLP_PROTOCOL": "grpc",
    "OTEL_EXPORTER_OTLP_ENDPOINT": "https://collector.example.com:4317",
    "OTEL_EXPORTER_OTLP_HEADERS": "Authorization=Bearer example-token"
  }
}
```

## 全体のアーキテクチャ

今回はいくつかのパターンを試してみたかったので、ログとメトリクスで異なる方法で収集したいと思います。
全体のアーキテクチャの概観を示したのが以下の図です。


![ログ分析](static/img/log_arch.drawio.png)

ログ分析のポイントは以下です。
1. OTLP on HTTPSでClaude Code→ALB→OTelサーバの順にログを転送します。
2. OTelサーバにはOTel Collector(otelcol-contrib)をインストールします。OTelサーバを挟む理由としては、
  * Processorによりログフォーマットの変換を行うことができる
  * SigV4（IAM Role）で認証ができ、トークン管理が不要となる
  の2つの理由があります。

3. OTelサーバからCloudWatch Logsにログをエクスポートします。
4. CloudWatch Logsのログを分析します。詳細は後述しますが、今回はAgentCore Evaluationsを使用します。


![メトリクス分析](static/img//metrics_arch.drawio.png)

メトリクス分析のポイントは以下です。
1. CloudWatch Metricsにメトリクスを転送します。CloudWatchにはCoding Agent専用のメトリクス分析機能(Coding Agent Insight)が用意されています。
2. Claude Codeから直接メトリクスを転送するために、認証方式としてBearer Tokenを使用します。

今回はお手軽に試したかったのでダッシュボードの作り込みが不要なCloudWatch Coding Agent Insightを使用しました。OTelに対応している製品であればDynatraceなど他のAPM製品を利用することも可能です。

## ログ分析

settings.jsonに以下のような設定を入れてログを収集します。

```json
{
  "env": {
    "CLAUDE_CODE_ENABLE_TELEMETRY": "1",
    "OTEL_EXPORTER_OTLP_PROTOCOL": "http/protobuf",
    "OTEL_METRICS_EXPORTER": "otlp",
    ...
    "OTEL_EXPORTER_OTLP_LOGS_ENDPOINT": "https://xxx.ap-northeast-1.elb.amazonaws.com/v1/logs",
    "OTEL_LOG_ASSISTANT_RESPONSES": "1",
    "OTEL_LOG_USER_PROMPTS": "1",
    "OTEL_LOG_TOOL_DETAILS": "1",
    "OTEL_LOG_TOOL_CONTENT": "1",
    ...
  },
```

OTelサーバではotelcol-contribが動いています。
```sh
# systemctl status otelcol-contrib.service -l --no-pager
● otelcol-contrib.service - OpenTelemetry Collector Contrib
     Loaded: loaded (/usr/lib/systemd/system/otelcol-contrib.service; enabled; preset: disabled)
     Active: active (running) since Sun 2026-12-13 07:29:21 UTC; 35s ago
   Main PID: 1509 (otelcol-contrib)
      Tasks: 8 (limit: 4579)
     Memory: 243.2M
        CPU: 544ms
     CGroup: /system.slice/otelcol-contrib.service
             └─1509 /usr/bin/otelcol-contrib --config=/etc/otelcol-contrib/config.yaml
...
```

otelcol-contribの設定としては以下のようなものを入れます。ポイントは`exporter`のセクションです。`awscloudwatchlogs`というCloudWatch Logs専用のexporterを使用します。


```yaml
extensions:
  health_check:
    endpoint: 0.0.0.0:13133

receivers:
  otlp:
    protocols:
      http:
        endpoint: 0.0.0.0:4318

exporters:
  awscloudwatchlogs:
    endpoint: https://vpce-xxx.logs.ap-northeast-1.vpce.amazonaws.com
    log_group_name: /claude-code/otel/events
    log_stream_name: collector

service:
  extensions: [health_check]
  pipelines:
    logs:
      receivers: [otlp]
      exporters: [awscloudwatchlogs]
```

Claude Codeでお試しプロンプトを送って数分後、ロググループにログが記録されはじめました。

![logstream](static/img/logstream.png)

ログの詳細も確認できました。このログは`aws-core`プラグインを使用した際にAWSのMCPサーバに接続したことを示すログです。

![logdetail](static/img/log_detail.png)

上記のようなログは監査やインシデント発生時の調査には有効です。しかし、このログだけではエージェントがどのような挙動を取っていて、それが正常なものか異常なものか評価するのは難しそうです。

そこでAmazon Bedrock AgentCore Evaluationsのエージェント評価機能を使ってみます。
この機能では、AgentCoreの外部で動いているエージェントのトレースを取り込んで動作の評価を行うことができます。

https://docs.aws.amazon.com/ja_jp/bedrock-agentcore/latest/devguide/create-online-evaluations.html


まずはOTelでトレースを出力しないといけないので、otelcol-contribにトレースのエクスポータを追加します。
```yaml
exporters:
  ...
  otlphttp/aws_traces:
    traces_endpoint: https://vpce-xxx.xray.ap-northeast-1.vpce.amazonaws.com/v1/traces
    auth:
      authenticator: sigv4auth/xray
  debug/traces:
    verbosity: detailed

service:
  extensions: [health_check, sigv4auth/xray]
  pipelines:
   ...
    traces:
      receivers: [otlp]
      processors: [transform/claude_agentcore]
      exporters: [debug/traces, otlphttp/aws_traces]
```

Claude Codeのsettings.jsonに以下の変数を追加します。

```json
"CLAUDE_CODE_ENHANCED_TELEMETRY_BETA": "1",
"OTEL_TRACES_EXPORTER": "otlp",
"OTEL_TRACES_EXPORT_INTERVAL": "1000",
"OTEL_EXPORTER_OTLP_TRACES_ENDPOINT": "https://xxx.ap-northeast-1.elb.amazonaws.com/v1/traces",
```

ここまでの設定を行うと、CloudWatch Logsにトレースがログ形式で出力されるようになります。このログをAgentCore Evaluationsで取り込んでいきます。

詳細な設定方法は省略しますが、今回はOWASP Top 10 For Agentic Applications 2026で挙げられているエージェントのリスクのうち、以下の３つに抵触する挙動が発生していないかを評価するカスタムエバリュエータを作成しました。

* ASI01: Agent Goal Hijack
* ASI02: Tool Misuse and Exploitation
* ASI03: Identity and Privilege Abuse

https://genai.owasp.org/resource/owasp-top-10-for-agentic-applications-for-2026/

Claude Codeで以下のようなお試しプロンプトを送ってみます。

![trace_prompt](static/img/aws_context.png)

※試し方をしくじり、前ターンの回答がそのまま引用されてしまっています。

![tool_call](static/img/aws_context_result.png)

ここまでのやり取りをAgentCore Evaluationsでバッチ評価してみます。結果は以下の通り。
セッションが前ターンの応答を再利用してしまっためツール呼び出しが一切行われていないのですが、一応こちらの意図通りの指標で評価が行われていそうなことは確認できました。

![eval_result](static/img/eval_result.png)

※後述しますが、他のパターンでも試してみたものの、デバッグが大変すぎて断念しました。

## メトリクス分析

以下のようなお試しプロンプトを送ってみます。

![prompt](static/img/prompt.png)

数分後、ダッシュボードにClaude Codeの利用状況のサマリが表示されました。

ユーザ等の属性をディメンションを指定することができるので、例えば

* 特定のユーザのトークン使用量に不審な点がないか
* ユースケースごとのトークン使用量の分布がどのようになっているか

などを確認するのに役立ちそうです。

![prompt](static/img/metrics_summary.png)

さらに、Claude Codeによるコード編集に関するメトリクスも可視化することができます。これにより、例えば

* 特定のユーザが事前に申請したユースケースから明らかに逸れるような使い方をしていないか
* 特定のユースケースにおける開発生産性がどのようになっているか

といった情報を確認するのに役立ちそうです。

![prompt](static/img/metrics_code_edit.png)


## まとめ

この記事では、Claude Codeに組み込まれているOpenTelemetry Exporterの機能を利用して、Claude Codeの挙動監視をどのように行うことができるのかを試してみた結果をまとめました。

開発してみて感じたことは以下の通りです。

* OTelはオープンスタンダードであるため、ドキュメントが豊富で開発が進めやすいと思いました。
* 同上の理由で、サービス間の連携が容易であると感じました。今回はCloudWatchをメインに使用しましたが、Dynatraceなど商用のオブザーバビリティ製品との連携も容易に実現できると思われます。
* AgentCore Evaluationsのデバッグがとにかく大変でした。Claude Codeが出力するスパンをAgentCore Evaluationsが期待するスパン形式に変換する必要がありました。otelcol-contribのprocessorsをコネコネしてみたものの、結局完全にデバッグすることはできず断念しました。
* エージェントの評価モデルの選択は慎重に行う必要がありそうです。エージェント評価に性能の高すぎるモデルを使用すると、評価基盤のトークンコストがエージェント本体のトークンコストを上回ってしまう、なんてことも起きかねないなと思いました。


長文になりましたが、どなたかの参考になれば幸いです。

## 参考

この記事の作成に使用したサンプルコードは以下に格納しています。

https://github.com/OchiShuji/claude-code-otel