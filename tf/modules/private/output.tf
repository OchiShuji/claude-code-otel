output "alb_dns_name" {
  description = "ALB DNS name (OTLP/HTTP endpoint for Claude Code)"
  value       = aws_lb.otel_alb.dns_name
}

output "otlp_endpoint" {
  description = "Value for OTEL_EXPORTER_OTLP_ENDPOINT"
  value       = "https://${aws_lb.otel_alb.dns_name}"
}

output "ca_cert_path" {
  description = "CA certificate file for NODE_EXTRA_CA_CERTS"
  value       = abspath(local_file.otel_ca_cert.filename)
}
