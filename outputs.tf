# Terraform Outputs

output "instance_name" {
  description = "Name of the created GCE instance."
  value       = google_compute_instance.redis_vm.name
}

output "redis_internal_ip" {
  description = "Static internal IPv4 address reserved for Redis & internal VPC ntfy (Fixed forever, 100% Free)."
  value       = google_compute_address.redis_static_internal_ip.address
}

output "vm_external_ip" {
  description = "Static external IPv4 address reserved for the GCE instance."
  value       = google_compute_address.redis_static_external_ip.address
}

output "redis_port" {
  description = "Port number on which Redis is listening."
  value       = 6379
}

output "redis_maxmemory_mb" {
  description = "Configured Redis MaxMemory limit in MB."
  value       = var.redis_maxmemory_mb
}

output "ntfy_public_url" {
  description = "Public HTTPS URL for the ntfy iOS/Android mobile app (automatic Let's Encrypt via Caddy)."
  value       = var.enable_ntfy ? "https://${local.ntfy_effective_domain}" : null
}

output "ntfy_internal_url" {
  description = "Private VPC URL for Cloud Run backend NTFY_SERVER_URL (zero internet hop, private VPC egress)."
  value       = var.enable_ntfy ? "http://${google_compute_address.redis_static_internal_ip.address}:${var.ntfy_port}" : null
}

output "ntfy_admin_user" {
  description = "Admin username provisioned automatically on the self-hosted ntfy server."
  value       = var.enable_ntfy ? var.ntfy_admin_user : null
}

output "ntfy_admin_password" {
  description = "Admin password provisioned automatically for logging into the iPhone/Android ntfy app (view with `terraform output -raw ntfy_admin_password`)."
  value       = var.enable_ntfy ? local.ntfy_admin_password : null
  sensitive   = true
}

output "ntfy_access_token" {
  description = "Access token (NTFY_ACCESS_TOKEN) provisioned automatically for Cloud Run backend (view with `terraform output -raw ntfy_access_token`)."
  value       = var.enable_ntfy ? local.ntfy_access_token : null
  sensitive   = true
}

output "alert_policy_id" {
  description = "Google Cloud Monitoring Alert Policy ID."
  value       = google_monitoring_alert_policy.memory_high_alert.id
}

output "connection_uri_example" {
  description = "Example internal connection URI for applications."
  value       = "redis://:${var.redis_password}@${google_compute_address.redis_static_internal_ip.address}:6379"
  sensitive   = true
}
