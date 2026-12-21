# Turnaround on AWS

Run from the repository root on the deployment Mac. Use AWS profile
`turnaround` in Sydney and the SSH key pair at `~/.ssh/id_ed25519`.
Keep a secure copy of the local Terraform state in this directory after apply.
If state is missing, recover it before applying again.

1. Run `make aws-plan`. Check the account, resources and current public IPv4.
2. Run `make aws-apply` and review the interactive plan. This starts billable resources.
3. After SSH is ready, run `make aws-deploy`. Verify the SSH fingerprint against
   the instance console output when prompted. This builds the application from
   Git HEAD on Ubuntu. The first deployment generates secrets in
   `~/turnaround/.env` on the server. Allow time for HTTPS issuance.
4. Run `make aws-user` to create a login or reset an existing password.
5. To enable FlightAware, connect with
   `ssh -o HostKeyAlias=turnaround-$(terraform -chdir=infra/aws output -raw instance_id) -i ~/.ssh/id_ed25519 ubuntu@52.63.201.3`.
   Edit `~/turnaround/.env` to add FLIGHT_API_KEY and rerun
   `make aws-deploy` locally. Keep secrets off Git.

Use `make aws-stop`, `make aws-start` and `make aws-status` for routine operation.
Status reports EC2 state. Start also checks HTTPS. If your public IPv4 changes,
review and apply again to update SSH access. Web access stays public.
The default VPC needs a public subnet with outbound internet connectivity.

PostgreSQL and Caddy use Docker volumes on the encrypted root EBS disk.
Stopping preserves the disk. A retained disk after termination requires manual
recovery. Keep separate backups. Never use destroy or remove Docker volumes
for routine shutdown. Storage and public IPv4 charges can continue while stopped.

## Low-traffic defaults

The Sydney host uses Ubuntu ARM64 on a t4g.micro with 1 GiB RAM and a
12 GiB gp3 root disk. Standard CPU credits cap sustained CPU use after
credits run out. Builds can be slower on a fresh instance. Deployment
serializes Compose operations and enables 1 GiB of swap on the encrypted
disk. Container logs rotate at 5 MB with three files per service.

Check free space with `df -h /` and `sudo docker system df` on the host
after deployments. Database photos, build cache and images share this disk.
Check memory with `free -h` and `sudo docker stats --no-stream` during
roster imports. Stop the instance outside working hours to save compute costs.
