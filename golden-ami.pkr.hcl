packer {
  required_plugins {
    amazon = {
      version = ">= 1.3.1"
      source  = "github.com/hashicorp/amazon"
    }
    ansible = {
      version = ">= 1.1.1"
      source  = "github.com/hashicorp/ansible"
    }
  }
}

variable "aws_region" {
  type    = string
  default = "us-east-1"
}

# Reuse the existing cxen-prd-vpc (AQA runners account, 016697166399) — it
# already has public subnets and needs no new networking for a build.
variable "vpc_name" {
  type    = string
  default = "cxen-prd-vpc"
}

variable "ubuntu_release" {
  type    = string
  default = "26.04"
}

variable "ubuntu_codename" {
  type    = string
  default = "resolute"
}

# Fallback if 26.04 blocks on missing package support:
# ubuntu_release = "24.04", ubuntu_codename = "noble"

variable "amd64_instance_type" {
  type    = string
  default = "t3.medium"
}

variable "arm64_instance_type" {
  type    = string
  default = "t4g.medium"
}

variable "ami_version" {
  type    = string
  default = "dev"
}


locals {
  build_date = formatdate("YYYY-MM-DD", timestamp())
  ami_name   = "golden-ami-ubuntu-${var.ubuntu_release}"
  common_tags = {
    Owner     = "devops"
    BaseOS    = "ubuntu-${var.ubuntu_release}"
    BuildDate = local.build_date
    Version   = var.ami_version
    Type      = "golden-ami"
  }
}

data "amazon-ami" "ubuntu_amd64" {
  filters = {
    name                = "ubuntu/images/hvm-ssd-gp3/ubuntu-${var.ubuntu_codename}-${var.ubuntu_release}-amd64-server-*"
    root-device-type    = "ebs"
    virtualization-type = "hvm"
  }
  owners      = ["099720109477"]
  most_recent = true
  region      = var.aws_region
}

data "amazon-ami" "ubuntu_arm64" {
  filters = {
    name                = "ubuntu/images/hvm-ssd-gp3/ubuntu-${var.ubuntu_codename}-${var.ubuntu_release}-arm64-server-*"
    root-device-type    = "ebs"
    virtualization-type = "hvm"
  }
  owners      = ["099720109477"]
  most_recent = true
  region      = var.aws_region
}

source "amazon-ebs" "amd64" {
  region           = var.aws_region
  source_ami       = data.amazon-ami.ubuntu_amd64.id
  instance_type    = var.amd64_instance_type
  ssh_username     = "ubuntu"
  ami_name         = "${local.ami_name}-amd64-${local.build_date}"
  ami_description  = "COAX Golden AMI (amd64) - Ubuntu ${var.ubuntu_release}, hardened, Docker + Portainer"

  vpc_filter {
    filters = {
      "tag:Name" = var.vpc_name
    }
  }
  subnet_filter {
    filters = {
      "tag:Name" = "${var.vpc_name}-public-*"
    }
    most_free = true
    random    = false
  }

  tags     = merge(local.common_tags, { Architecture = "amd64", Name = "${local.ami_name}-amd64-${local.build_date}" })
  run_tags = merge(local.common_tags, { Architecture = "amd64", Name = "packer-builder-golden-ami-amd64" })
}

source "amazon-ebs" "arm64" {
  region           = var.aws_region
  source_ami       = data.amazon-ami.ubuntu_arm64.id
  instance_type    = var.arm64_instance_type
  ssh_username     = "ubuntu"
  ami_name         = "${local.ami_name}-arm64-${local.build_date}"
  ami_description  = "COAX Golden AMI (arm64) - Ubuntu ${var.ubuntu_release}, hardened, Docker + Portainer"

  vpc_filter {
    filters = {
      "tag:Name" = var.vpc_name
    }
  }
  subnet_filter {
    filters = {
      "tag:Name" = "${var.vpc_name}-public-*"
    }
    most_free = true
    random    = false
  }

  tags     = merge(local.common_tags, { Architecture = "arm64", Name = "${local.ami_name}-arm64-${local.build_date}" })
  run_tags = merge(local.common_tags, { Architecture = "arm64", Name = "packer-builder-golden-ami-arm64" })
}



# Single build block, single Ansible playbook shared by both arches — this is
# what keeps amd64/arm64 configuration bit-for-bit equivalent.
build {
  name = "golden-ami"
  sources = [
    "source.amazon-ebs.amd64",
    "source.amazon-ebs.arm64",
  ]

  provisioner "shell" {
    inline = [
      "cloud-init status --wait || true",
      "sudo apt-get update -qq",
      "sudo apt-get install -y -qq python3",
    ]
  }

  provisioner "ansible" {
    playbook_file   = "./ansible/playbook.yml"
    user            = "ubuntu"
    extra_arguments = ["--extra-vars", "ansible_python_interpreter=/usr/bin/python3"]
  }

  # Image hygiene: no carried-over identity so every launched instance
  # generates its own machine-id / SSH host keys / cloud-init first-boot run.
  provisioner "shell" {
    inline = [
      "sudo cloud-init clean --logs --seed",
      "sudo truncate -s 0 /etc/machine-id",
      "sudo rm -f /var/lib/dbus/machine-id",
      "sudo ln -sf /etc/machine-id /var/lib/dbus/machine-id",
      "sudo rm -f /etc/ssh/ssh_host_*",
      "sudo rm -f /home/ubuntu/.bash_history /root/.bash_history",
      "sync",
    ]
  }

  post-processor "manifest" {
    output     = "manifest.json"
    strip_path = true
  }
}

