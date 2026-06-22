# pfsense-backup

A shell script that pulls `/cf/conf/config.xml` from a pfSense firewall over SCP and maintains a **Grandfather-Father-Son (GFS)** backup rotation on a separate Linux or NAS backup server:

| Tier | Default retention |
|------|------------------|
| Daily | 7 |
| Weekly | 4 |
| Monthly | 12 |

The script runs once per day from cron and decides internally whether today's backup should also be promoted to the weekly and/or monthly set.

---

## Requirements

- A Linux or Unix-based backup server (the machine that will store the backups)
- `bash`, `ssh`, `scp`, and `flock` — all standard on most Linux distros
- SSH access to pfSense enabled
- A dedicated limited pfSense user account (see setup below)

---

## Installation

### 1. Generate a dedicated SSH key on the backup server

Create a passphrase-less key so cron can use it unattended. Give it a dedicated name to keep it separate from your personal keys.

```bash
ssh-keygen -t ed25519 -f ~/.ssh/pfsense_backup -N ""
chmod 600 ~/.ssh/pfsense_backup
```

### 2. Enable SSH on pfSense

In the pfSense web GUI, go to **System > Advanced > Admin Access**, scroll to the **Secure Shell** section and:

- Check **Enable Secure Shell**
- Set **SSHd Key Only** to **Public Key Only** or **Both**
- Save

### 3. Create a dedicated backup user on pfSense

Using a limited dedicated account is safer than reusing the `admin` account.

1. Go to **System > User Manager > Add**
2. Set a username (e.g. `backup`) and a strong password (it won't be used, but pfSense requires one)
3. Under **Effective Privileges**, add: **User - System: Copy files (scp)**
4. In the **Authorized SSH Keys** field, paste the contents of `~/.ssh/pfsense_backup.pub` from your backup server:
   ```bash
   cat ~/.ssh/pfsense_backup.pub
   ```
5. Save

### 4. Test the connection

Before deploying, confirm the key works and no password is required:

```bash
scp -i ~/.ssh/pfsense_backup backup@fw.example.com:/cf/conf/config.xml /tmp/test.xml
```

It should download silently with no password prompt. If it prompts for a password, see [Troubleshooting](#troubleshooting).

### 5. Install the script

```bash
sudo cp pfsense-backup.sh /usr/local/sbin/pfsense-backup.sh
sudo chmod 700 /usr/local/sbin/pfsense-backup.sh
```

### 6. Create the backup directory and lock down permissions

`config.xml` contains password hashes, pre-shared keys, RADIUS secrets, and other sensitive data. Restrict access accordingly.

```bash
sudo mkdir -p /srv/backups/pfsense
sudo chmod 700 /srv/backups/pfsense
```

### 7. Edit the configuration block

Open `/usr/local/sbin/pfsense-backup.sh` and edit the variables at the top:

```bash
PFSENSE_HOST="fw.example.com"      # hostname or IP of your firewall
PFSENSE_USER="backup"              # the limited user created in step 3
SSH_KEY="$HOME/.ssh/pfsense_backup"
SSH_PORT=22
BACKUP_ROOT="/srv/backups/pfsense" # where backups will be stored
```

Retention counts and GFS promotion days can also be adjusted here:

```bash
DAILY_KEEP=7
WEEKLY_KEEP=4
MONTHLY_KEEP=12
WEEKLY_DAY=7    # 7 = Sunday (1=Mon .. 7=Sun)
MONTHLY_DAY=1   # 1st of the month
```

### 8. Schedule with cron

Add a single daily cron entry. The script handles weekly and monthly promotion internally.

```bash
crontab -e
```

```cron
0 1 * * * /usr/local/sbin/pfsense-backup.sh
```

To receive an email if the script fails, add `MAILTO` at the top of your crontab:

```cron
MAILTO=you@example.com
0 1 * * * /usr/local/sbin/pfsense-backup.sh
```

---

## Backup layout

```
/srv/backups/pfsense/
├── daily/
│   ├── config-fw.example.com-20260622-010000.xml
│   └── ...
├── weekly/
│   └── ...
└── monthly/
    └── ...
```

Files are named `config-<hostname>-<YYYYMMDD-HHMMSS>.xml`.

Logs are written to `/var/log/pfsense-backup.log`.

---

## Troubleshooting

**Password prompt when running scp**

- Check key permissions: `chmod 600 ~/.ssh/pfsense_backup`
- Confirm the public key is pasted into the pfSense user's **Authorized SSH Keys** field
- Confirm SSH key auth is allowed under **System > Advanced > Admin Access > Secure Shell**
- Use verbose mode to diagnose: `ssh -i ~/.ssh/pfsense_backup -v backup@fw.example.com`

**`scp failed` in the log**

- Verify pfSense SSH is reachable from the backup server on the configured port
- Confirm the user has the **User - System: Copy files (scp)** privilege and no more
- Check that a firewall rule isn't blocking SSH from the backup server to pfSense

**`Downloaded file doesn't look like a pfSense config`**

- The script validates the download contains `<pfsense` before saving it
- Log in to pfSense manually and check that `/cf/conf/config.xml` exists and is readable

---

## Security notes

- The private key has no passphrase by necessity for unattended operation. Keep it readable only by the user running the cron job (`chmod 600`)
- The pfSense `backup` user should have **only** the scp privilege — no shell, no admin access
- Run the backup pull over a trusted network path (LAN, management VLAN, or VPN) rather than over the WAN
- `config.xml` contains sensitive secrets in plaintext. Consider encrypting the backup directory at rest (e.g. with LUKS, ZFS encryption, or a tool like `gpg`)

---

## License

MIT
