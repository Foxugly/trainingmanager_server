# systemd units (Training Manager)

Versioned source for the app's systemd units. Installed by root on every deploy, from its
own git mirror (`.github/workflows/deploy.yml`) - never copied by hand from the app's tree.

| File | Role |
|---|---|
| `tm-env-fetch.service` | oneshot: fetch SSM secrets into `/run/tm/.env` |
| `tm-gunicorn.service` | the API (gunicorn), `User=tm` |
| `tm-weekly-recap.service` | oneshot: `manage.py send_weekly_recaps`, `User=tm` |
| `tm-weekly-recap.timer` | runs the recap service Monday 07:00 (`Persistent=true`) |
| `tm-session-reminder.service` | oneshot: `manage.py send_session_reminders`, `User=tm` |
| `tm-session-reminder.timer` | runs the reminder service daily 07:00 (`Persistent=true`); notifies athletes of tomorrow's sessions |
| `tm-audit-purge.service` | oneshot: `manage.py purge_audit_log`, `User=tm` |
| `tm-audit-purge.timer` | runs the purge service Sunday 03:30 (`Persistent=true`); deletes audit rows older than the retention window |
| `tm-digest.service` | oneshot: `manage.py send_digests`, `User=tm` |
| `tm-digest.timer` | runs the digest service daily 07:30 (`Persistent=true`); one summary of the prior day's notifications for digest users |
| `tm-attachment-purge.service` | oneshot: `manage.py purge_pending_attachments`, `User=tm` |
| `tm-attachment-purge.timer` | runs the purge daily 04:00 (`Persistent=true`); deletes `pending` uploads older than 24 h (row + S3 object) |

A new unit must be added to the list in `.github/workflows/deploy.yml`. Check with
`systemctl list-timers 'tm-*'` that each `*.timer` in this directory is listed.

Run one by hand: `sudo systemctl start tm-weekly-recap.service` (real run). A dry run, as the unit runs it:

```bash
sudo systemd-run --wait --pipe --quiet --uid=tm --gid=tm \
  -p EnvironmentFile=/run/tm/.env -p Environment=DJANGO_SETTINGS_MODULE=django-trainingmanager.settings.prod \
  -p WorkingDirectory=/srv/tm/trainingmanager_server \
  /srv/tm/trainingmanager_server/.venv/bin/python manage.py send_weekly_recaps --dry-run
```

`send_session_reminders` and `purge_audit_log` take `--dry-run` too.
