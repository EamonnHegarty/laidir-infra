variable "name" {
  description = "Name prefix, e.g. laidir-prod."
  type        = string
}

variable "api_id" {
  description = "HTTP API ID to protect."
  type        = string
}

variable "stage_name" {
  description = "Stage to throttle (usually $default)."
  type        = string
}

variable "request_threshold" {
  description = "Trip when the API receives more than this many requests in 5 minutes. Keep it below 300 x the /v1 rate limit so a single client at full rate trips it. Measured peak: 18 per 5 minutes (2026-12)."
  type        = number
  default     = 2000
}

variable "table_name" {
  description = "DynamoDB table whose consumed write units are watched."
  type        = string
}

variable "write_threshold" {
  description = "Trip when the table consumes more than this many write units in 5 minutes. Measured peak: 14 per 5 minutes (2026-12)."
  type        = number
  default     = 5000
}

variable "alerts_topic_arn" {
  description = "Existing alerts topic (email) that is also notified when the breaker trips and recovers."
  type        = string
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary for the breaker's execution role."
  type        = string
}
