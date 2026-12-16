resource "oci_core_instance" "instance" {
  availability_domain = var.availability_domain
  compartment_id      = var.compartment_id
  shape               = var.shape
  display_name        = var.display_name

  create_vnic_details {
    subnet_id        = var.subnet_id
    assign_public_ip = true
    private_ip       = var.private_ip
  }

  source_details {
    source_type             = "image"
    source_id               = var.image_id
    boot_volume_size_in_gbs = var.boot_volume_size_in_gbs
  }

  shape_config {
    ocpus         = var.ocpus
    memory_in_gbs = var.memory_in_gbs
  }

  metadata = {
    ssh_authorized_keys = var.ssh_authorized_key
    user_data = base64encode(templatefile("${path.module}/templates/user_data.sh",
      {
        token                 = var.cluster_token,
        k3s_version           = var.k3s_version,
        k3s_server_private_ip = var.k3s_server_private_ip,
        tailscale_auth_key    = var.tailscale_auth_key
      }
    ))
  }

  freeform_tags = var.freeform_tags

  # OCI accepts user data only at launch. Changes should apply on the next rebuild.
  # private_ip is ForceNew on the VNIC and the running instances have it only
  # as an assigned (not requested) address, so ignoring it avoids a replacement
  # now while still applying it whenever the instance is created.
  lifecycle {
    ignore_changes = [metadata["user_data"], create_vnic_details[0].private_ip]
  }
}
