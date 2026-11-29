# Setup and troubleshooting

## Automatic setup

Run `start.bat` in the project root. Nothing else is required.

To set up another computer with a copy of the current database, see
[NEW_COMPUTER_SETUP.md](NEW_COMPUTER_SETUP.md).

## Manual setup

```powershell
# API
cd SocietyConnect_API
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
copy .env.example .env            # then set the DB password, SECRET_KEY and FIELD_ENCRYPTION_KEY
.\.venv\Scripts\python.exe manage.py init_db
.\.venv\Scripts\python.exe manage.py runserver 127.0.0.1:8000

# Web (second terminal)
cd SocietyConnect_WEB
npm install
npm run dev
```

`init_db` is safe to run repeatedly. It creates the database and the `SocietyConnectMaster` schema when
missing, applies new SQL scripts and creates the first super administrator. Demo data is loaded only on that
first run, and only when `SEED_DEMO=true` and `DEBUG=true`.

## Configuration (`SocietyConnect_API\.env`)

Every setting is described in `.env.example`. The important ones:

| Setting | Purpose |
|---|---|
| `DB_CONNECTION` | `Host=..;Port=..;Database=..;Username=..;Password=..;SearchPath=SocietyConnectMaster` |
| `SECRET_KEY` | Signs login tokens and file links |
| `FIELD_ENCRYPTION_KEY` | Encrypts identity-proof numbers. **Back it up**; changing it makes old values unreadable |
| `DEBUG` | `true` only for development |
| `SEED_DEMO`, `DEMO_PASSWORD` | Demo data on first run |
| `DEMO_LOGIN` | One-click demo accounts on the sign-in screen. Empty = on only when `DEBUG` and `SEED_DEMO` are true |
| `ADMIN_EMAIL`, `ADMIN_PASSWORD` | First super administrator |
| `PG_BIN` (optional) | Folder containing `libpq.dll` if PostgreSQL is installed in a custom location |

Web settings (`SocietyConnect_WEB\.env`, optional): `API_PROXY_TARGET`, `VITE_FIREBASE_*`.

## Optional integrations

```powershell
.\.venv\Scripts\python.exe -m pip install -r requirements-optional.txt
```

Needed only for Cloudinary or Firebase push.

## Reset the demo data

This **deletes all data** in the database:

```powershell
$env:PGPASSWORD = "<password>"
& "C:\Program Files\PostgreSQL\18\bin\psql.exe" -h localhost -U postgres -d postgres -c 'DROP DATABASE "SocietyConnect" WITH (FORCE)'
.\start.bat
```

If a first run is interrupted while demo data is loading, reset the database this way.

If `SocietyConnect_DB\snapshot` exists (it does after creating a setup package), `start.bat` rebuilds a
missing database from that copy instead of loading fresh demo data. Move the folder elsewhere first to get
fresh demo data.

## Tests

```powershell
.\start.bat -Test
```

The end-to-end API tests drop, create and seed `SocietyConnect_Test` on every run. The development
database is not touched.

## Troubleshooting

| Message | What to do |
|---|---|
| `Port 8000 / 5173 is already in use` | Close the earlier SocietyConnect window or the other program |
| `no pq wrapper available` | Install PostgreSQL client libraries or set `PG_BIN` in `.env` |
| `DLL load failed ... Application Control policy` | Windows blocked an unsigned library. The core application avoids compiled Python packages; optional packages (Firebase) depend on one and may be blocked on such machines. Ask your IT administrator rather than disabling the policy |
| `password authentication failed` | Correct the password in `DB_CONNECTION` |
| `This account has been disabled` / pending | An administrator manages this under **Users and roles** |
| Five wrong passwords | The account unlocks after 15 minutes |
| Camera does not open at the gate | Browsers allow the camera only on `localhost` or HTTPS; codes can always be typed |
