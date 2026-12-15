locals {
  k3s_worker_count = 1
  k3s_version      = yamldecode(file("${path.module}/k3s-version.yaml")).k3s_version

  # Fixed so a replacement server comes back on the address the worker's
  # first-boot user_data already points at (K3S_URL). Must sit inside the
  # core-subnet CIDR (10.0.1.0/24).
  k3s_server_private_ip = "10.0.1.86"
}

resource "random_string" "k3s_token" {
  length  = 64
  special = false
}

module "oci_compartment" {
  source                = "./modules/compartment"
  name                  = "production"
  description           = "Production compartment"
  parent_compartment_id = var.parent_compartment_id
  freeform_tags         = { Name = "core-compartment" }
}

module "oci_network" {
  source                = "./modules/network"
  depends_on            = [module.oci_compartment]
  compartment_id        = module.oci_compartment.compartment_id
  cidr_block            = "10.0.0.0/16"
  vcn_name              = "core-vcn"
  dns_label             = "corevcn"
  subnet_cidr_block     = "10.0.1.0/24"
  subnet_name           = "core-subnet"
  subnet_dns_label      = "coresubnet"
  internet_gateway_name = "core-igw"
  route_table_name      = "core-rt"
}

module "oci_k3s_server" {
  source                  = "./modules/instance"
  depends_on              = [module.oci_network]
  count                   = 1
  availability_domain     = "XINj:UK-LONDON-1-AD-1"
  compartment_id          = module.oci_compartment.compartment_id
  shape                   = "VM.Standard.A1.Flex"
  ocpus                   = 2
  memory_in_gbs           = 12
  display_name            = "oci-k3s-server"
  subnet_id               = module.oci_network.subnet_id
  image_id                = "ocid1.image.oc1.uk-london-1.aaaaaaaagghl3ftxsfnrszgcsqy2voqkybm5q5zi7f6h6y452qv5o2txe6eq"
  ssh_authorized_key      = var.ssh_authorized_key
  cluster_token           = random_string.k3s_token.result
  k3s_version             = local.k3s_version
  tailscale_auth_key      = var.tailscale_auth_key
  private_ip              = local.k3s_server_private_ip
  boot_volume_size_in_gbs = 100
  freeform_tags           = { Name = "oci-k3s-server" }
}

check "k3s_server_private_ip" {
  assert {
    condition     = module.oci_k3s_server[0].private_ip == local.k3s_server_private_ip
    error_message = "oci-k3s-server's private IP (${module.oci_k3s_server[0].private_ip}) differs from local.k3s_server_private_ip (${local.k3s_server_private_ip}). Workers join the pinned address, so replace the server and every worker to roll out a change."
  }
}

module "oci_k3s_workers" {
  source                  = "./modules/instance"
  depends_on              = [module.oci_network, module.oci_k3s_server]
  count                   = local.k3s_worker_count
  availability_domain     = "XINj:UK-LONDON-1-AD-1"
  compartment_id          = module.oci_compartment.compartment_id
  shape                   = "VM.Standard.A1.Flex"
  ocpus                   = 2
  memory_in_gbs           = 12
  display_name            = "oci-k3s-worker-${count.index + 1}"
  subnet_id               = module.oci_network.subnet_id
  image_id                = "ocid1.image.oc1.uk-london-1.aaaaaaaagghl3ftxsfnrszgcsqy2voqkybm5q5zi7f6h6y452qv5o2txe6eq"
  ssh_authorized_key      = var.ssh_authorized_key
  cluster_token           = random_string.k3s_token.result
  k3s_version             = local.k3s_version
  tailscale_auth_key      = var.tailscale_auth_key
  k3s_server_private_ip   = local.k3s_server_private_ip
  boot_volume_size_in_gbs = 100
  freeform_tags           = { Name = "oci-k3s-worker-${count.index + 1}" }
}
