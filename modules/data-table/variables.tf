variable "name" {
  description = "Table name, e.g. laidir-prod-data."
  type        = string
}

variable "deletion_protection" {
  description = "Block table deletion (DeleteTable fails until this is turned off)."
  type        = bool
  default     = true
}

variable "point_in_time_recovery" {
  description = "Continuous backups with 35-day point-in-time restore. Costs ~$0.20/GB-month, negligible at personal scale."
  type        = bool
  default     = true
}

variable "max_write_request_units" {
  description = "Most write request units per second the table (and, separately, each GSI) may use. DynamoDB throttles above it. Caps the cost of a write flood."
  type        = number
  default     = 200
}

variable "max_read_request_units" {
  description = "Most read request units per second the table (and, separately, each GSI) may use. DynamoDB throttles above it."
  type        = number
  default     = 400
}
