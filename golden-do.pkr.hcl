packer {
  required_plugins {
    digitalocean = {
      version = ">= 1.4.0"
      source  = "github.com/digitalocean/digitalocean"
    }
    ansible = {
      version = ">= 1.1.1"
      source  = "github.com/hashicorp/ansible"
    }
  }
}

variable "do_api_token" {
  type      = string
  default   = env("DIGITALOCEAN_TOKEN")
  sensitive = true
}

locals {
  build_date = formatdate("YYYY-MM-DD-hhmm", timestamp())
}

source "digitalocean" "ubuntu" {
  api_token     = var.do_api_token
  image         = "ubuntu-24-04-x64"
  region        = "fra1"
  size          = "s-1vcpu-1gb"
  ssh_username  = "root"
  snapshot_name = "golden-do-ubuntu-24.04-${local.build_date}"
}

build {
  name    = "golden-do"
  sources = ["source.digitalocean.ubuntu"]

  provisioner "shell" {
    inline = [
      "cloud-init status --wait || true",
      "apt-get update -qq",
      "apt-get install -y -qq python3",
    ]
  }

  provisioner "ansible" {
    playbook_file = "./ansible/playbook.yml"
    user          = "root"
    use_proxy     = false
    ansible_env_vars = [
      "ANSIBLE_HOST_KEY_CHECKING=False",
    ]
    extra_arguments = [
      "--extra-vars",
      "ansible_python_interpreter=/usr/bin/python3 cloud_provider=digitalocean",
    ]
  }

  provisioner "shell" {
    inline = [
      "cloud-init clean --logs --seed",
      "truncate -s 0 /etc/machine-id",
      "rm -f /var/lib/dbus/machine-id",
      "ln -sf /etc/machine-id /var/lib/dbus/machine-id",
      "rm -f /etc/ssh/ssh_host_*",
      "rm -f /root/.bash_history",
      "sync",
    ]
  }

  post-processor "manifest" {
    output     = "manifest-do.json"
    strip_path = true
  }
}
