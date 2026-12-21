#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export AWS_PROFILE=turnaround AWS_REGION=ap-southeast-2 AWS_PAGER=""
ip=52.63.201.3
host=turnaround.luozihan.space
tf() { terraform -chdir=infra/aws "$@"; }
remote() {
  local mode=$1
  shift
  ssh "$mode" -o IdentitiesOnly=yes -o ConnectTimeout=10 -o HostKeyAlias="turnaround-$id" -i "$HOME/.ssh/id_ed25519" ubuntu@"$ip" "$@"
}
health() {
  for attempt in {1..36}; do
    if curl --max-time 4 -fs "https://$host/api/health" | grep -q '"ok"'; then
      echo "Ready https://$host"
      return
    fi
    sleep 5
  done
  echo "HTTPS health check failed. Check deployment and DNS." >&2
  return 1
}
case "$1" in
  plan|apply)
    tf init -input=false
    export TF_VAR_admin_ip
    TF_VAR_admin_ip=$(curl -4fsS --max-time 10 https://checkip.amazonaws.com)
    tf "$1"
    exit ;;
esac
id=$(tf output -raw instance_id) || { echo "Run make aws-plan and make aws-apply first." >&2; exit 1; }
[[ $id =~ ^i-[a-f0-9]+$ ]] || exit 1
state=$(aws ec2 describe-instances --instance-ids "$id" --filters Name=tag:Name,Values=turnaround-production --query 'Reservations[0].Instances[0].State.Name' --output text)
echo "$id $state"
case "$state" in running|pending|stopping|stopped) ;; *) exit 1 ;; esac
case "$1" in
  status) exit ;;
  stop)
    if [[ $state == pending ]]; then aws ec2 wait instance-running --instance-ids "$id"; fi
    if [[ $state == running || $state == pending ]]; then aws ec2 stop-instances --instance-ids "$id"; fi
    aws ec2 wait instance-stopped --instance-ids "$id"
    echo "Stopped"
    exit ;;
  start)
    if [[ $state == stopping ]]; then aws ec2 wait instance-stopped --instance-ids "$id"; fi
    if [[ $state == stopped || $state == stopping ]]; then aws ec2 start-instances --instance-ids "$id"; fi
    aws ec2 wait instance-running --instance-ids "$id" ;;
  deploy|user) [[ $state == running ]] || { echo "Start the instance first."; exit 1; } ;;
  *) exit 2 ;;
esac
bound=$(aws ec2 describe-addresses --public-ips "$ip" --query 'Addresses[0].InstanceId' --output text)
[[ $bound == "$id" ]] || { echo "Unexpected IP binding" >&2; exit 1; }
case "$1" in
  start) health ;;
  deploy)
    remote -T <<'REMOTE'
set -eu
cloud-init status --wait || test "$?" = 2
# Keep short build-time memory spikes off the 1 GiB RAM budget.
if [ ! -e /turnaround.swap ]; then
  sudo install -m 600 /dev/null /turnaround.swap
  sudo fallocate -l 1G /turnaround.swap
  sudo mkswap /turnaround.swap
fi
if ! grep -q '^/turnaround.swap ' /etc/fstab; then
  echo '/turnaround.swap none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
fi
if ! grep -q '^/turnaround.swap ' /proc/swaps; then
  sudo swapon /turnaround.swap
fi
if ! sudo docker compose version >/dev/null 2>&1; then
  sudo apt-get update
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y docker.io docker-compose-v2
fi
sudo systemctl enable --now docker
mkdir -p ~/turnaround
cd ~/turnaround
umask 077
if [ ! -e .env ]; then
  secret=$(openssl rand -hex 48)
  password=$(openssl rand -hex 32)
  printf 'SECRET_KEY=%s\nPOSTGRES_PASSWORD=%s\nHTTP_PORT=127.0.0.1:8080\nCORS_ORIGINS=https://turnaround.luozihan.space\n' "$secret" "$password" > .env
fi
REMOTE
    git archive HEAD backend/app backend/scripts backend/requirements.txt backend/Dockerfile frontend/src frontend/index.html frontend/package.json frontend/package-lock.json frontend/vite.config.js frontend/nginx.conf frontend/Dockerfile docker-compose.yml |
      remote -T 'cd turnaround && tar xf -'
    remote -T 'cd turnaround && cat > https.yml && sudo docker compose --parallel 1 -f docker-compose.yml -f https.yml up -d --build' < infra/aws/https.yml
    health ;;
  user)
    remote -t 'cd turnaround && sudo docker compose exec backend python -c "import getpass,runpy,sys; sys.argv=[sys.argv[0],input(\"Username > \"),getpass.getpass()]; runpy.run_module(\"scripts.create_user\",run_name=\"__main__\")"'
    ;;
esac
