# Deployment

## Before going live

- [ ] Start with an **empty database** and `SEED_DEMO=false`.
- [ ] `DEBUG=false` (this also disables the payment simulator).
- [ ] `DEMO_LOGIN=false`. Set it to `true` only on a public demonstration server with demo data, because
      anyone who opens the page can then sign in.
- [ ] New long random `SECRET_KEY` and `FIELD_ENCRYPTION_KEY`; back up the encryption key.
- [ ] Strong `ADMIN_PASSWORD` before the first run, then change it after signing in.
- [ ] `ALLOWED_HOSTS=your.domain`, `COOKIE_SECURE=true`, HTTPS only.
- [ ] A dedicated database user with a strong password (not `postgres`). It needs ownership of the database;
      create the database beforehand, and have an administrator run `CREATE EXTENSION pgcrypto` if the user
      lacks that right.
- [ ] Razorpay live keys and the webhook `https://your.domain/api/payments/webhook/`
      (events `payment.captured`, `payment.failed`).
- [ ] Review the Permissions screen.
- [ ] Back up PostgreSQL and the `media` folder (or use Cloudinary).

## Single Windows server

```powershell
.\start.bat -Prod -NoBrowser
```

This builds the React app and serves it with the API through **waitress** on `127.0.0.1:8000`. Put IIS, nginx
or Caddy in front for HTTPS, set `TRUST_PROXY=true`, and pass `X-Forwarded-For` and `X-Forwarded-Proto`.
Run the command as a Windows service (for example with NSSM) or a scheduled task at startup.

## Linux server

```bash
cd SocietyConnect_API
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt
.venv/bin/python manage.py init_db
(cd ../SocietyConnect_WEB && npm ci && npm run build)
.venv/bin/waitress-serve --listen=127.0.0.1:8000 --threads=8 config.wsgi:application
```

Example nginx location:

```nginx
client_max_body_size 12m;
location / {
    proxy_pass http://127.0.0.1:8000;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
}
```

## Scaling notes

- Rate limits and the scheduler live in the API process. With several processes, point Django's cache at a
  shared backend (Redis or Memcached). The scheduled job already uses a database lock; set
  `RUN_SCHEDULER=false` on all but one instance if preferred.
- Signed file links stay valid for six hours for anyone who has the link.
- The database pool holds up to 12 connections per process.
