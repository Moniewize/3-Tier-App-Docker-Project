#!/usr/bin/env bash
# create-vm.sh
# Creates the FormFlow production server on Azure:
#   - one Ubuntu Linux virtual machine with Docker installed
#   - a fixed public address that does not change when the machine restarts
#   - a firewall that allows ONLY port 22 (SSH, for deploying) and port 80 (the website)
# Run in Azure Cloud Shell (Bash):  bash create-vm.sh
#
# To remove everything later (stops all charges):  az group delete --name rg-formflow --yes --no-wait

set -euo pipefail

# ---- Settings (change here, nowhere else) ----------------------------------
RESOURCE_GROUP="rg-formflow"
LOCATION="denmarkeast"
VM_NAME="vm-formflow"
VM_SIZE="Standard_B2s"
ADMIN_USER="azureuser"
DISK_TYPE="StandardSSD_LRS"                 # Locally Redundant Storage, solid-state disk
KEY_FILE="$HOME/.ssh/formflow_deploy"       # a key pair used ONLY for deploying this project
# -----------------------------------------------------------------------------

echo "== 1. Resource group (a folder that holds everything we create, so one delete removes it all)"
az group create --name "$RESOURCE_GROUP" --location "$LOCATION" --tags project=formflow --output none

echo "== 2. Deploy key pair (private key stays in Cloud Shell; public key goes to the server)"
mkdir -p "$HOME/.ssh"
if [ ! -f "$KEY_FILE" ]; then
  # No passphrase, because the pipeline has no person to type one.
  ssh-keygen -t ed25519 -f "$KEY_FILE" -N "" -C "formflow-deploy" >/dev/null
  echo "created $KEY_FILE"
else
  echo "reusing existing $KEY_FILE"
fi

echo "== 3. Start-up instructions: install Docker on first boot"
cat > "$HOME/formflow-cloud-init.yaml" <<'EOF'
#cloud-config
package_update: true
packages:
  - ca-certificates
  - curl
runcmd:
  - install -m 0755 -d /etc/apt/keyrings
  - curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  - chmod a+r /etc/apt/keyrings/docker.asc
  - 'echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" > /etc/apt/sources.list.d/docker.list'
  - apt-get update
  - apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  - usermod -aG docker azureuser
  - mkdir -p /opt/formflow
  - chown azureuser:azureuser /opt/formflow
  - touch /var/lib/cloud/formflow-docker-ready
EOF

echo "== 4. Virtual machine (this takes a few minutes)"
az vm create \
  --resource-group "$RESOURCE_GROUP" \
  --name "$VM_NAME" \
  --location "$LOCATION" \
  --size "$VM_SIZE" \
  --image Ubuntu2204 \
  --admin-username "$ADMIN_USER" \
  --authentication-type ssh \
  --ssh-key-values "${KEY_FILE}.pub" \
  --storage-sku "$DISK_TYPE" \
  --public-ip-sku Standard \
  --public-ip-address-allocation static \
  --custom-data "$HOME/formflow-cloud-init.yaml" \
  --tags project=formflow \
  --output none

echo "== 5. Firewall: open port 80 (port 22 is already open for SSH, nothing else is)"
az vm open-port --resource-group "$RESOURCE_GROUP" --name "$VM_NAME" --port 80 --priority 1010 --output none

echo "== 6. Result"
IP=$(az vm show --resource-group "$RESOURCE_GROUP" --name "$VM_NAME" --show-details --query publicIps -o tsv)
echo "Public IP address: $IP"
echo
echo "Firewall rules now in place:"
NSG=$(az network nsg list --resource-group "$RESOURCE_GROUP" --query "[0].name" -o tsv)
az network nsg rule list --resource-group "$RESOURCE_GROUP" --nsg-name "$NSG" \
  --query "[].{name:name, port:destinationPortRange, access:access, priority:priority}" -o table
echo
echo "Wait about 3 minutes for Docker to install, then check it with:"
echo "  ssh -i $KEY_FILE -o StrictHostKeyChecking=accept-new $ADMIN_USER@$IP 'docker --version && docker compose version'"
