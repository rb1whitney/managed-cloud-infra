variable "project_name" { type = string }
variable "environment" { type = string }
variable "gcp_region" { type = string }
variable "project_id" { type = string }
variable "network_id" {
  type    = string
  default = ""
}
variable "subnetwork_id" {
  type    = string
  default = ""
}
variable "kms_key_id" {
  type    = string
  default = ""
}
variable "subnet_cidr" {
  type    = string
  default = "10.20.0.0/24"
}
variable "pod_cidr" {
  type    = string
  default = "10.100.0.0/16"
}
variable "service_cidr" {
  type    = string
  default = "10.101.0.0/16"
}
variable "deletion_protection" {
  type    = bool
  default = true
}
variable "enable_private_endpoint" {
  type    = bool
  default = false
}
variable "domain" {
  type    = string
  default = "local"
}
variable "enable_kubernetes_addons" {
  type    = bool
  default = false
}
variable "master_authorized_cidrs" {
  type = list(object({
    cidr_block   = string
    display_name = string
  }))
  default = [{
    cidr_block   = "10.0.0.0/8"
    display_name = "internal-network"
  }]
}
