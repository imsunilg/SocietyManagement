# SocietyConnect – Smart Society Management System

A full-stack application for housing societies and gated communities, with separate workspaces for the
**administrator, resident, security guard and committee member**.

| Folder | Contents |
|---|---|
| `SocietyConnect_DB` | PostgreSQL tables, views, triggers and stored functions |
| `SocietyConnect_API` | Django REST Framework API (Python) |
| `SocietyConnect_WEB` | React web application (Vite) |
| `SocietyConnect_DOC` | Setup, user guide, API, database and deployment documents |
| `scripts` | Local git auto-commit |

## Run it

Double-click **`start.bat`**, or from a terminal:

```powershell
.\start.bat
```

On every start it checks Python and Node.js, installs missing packages, **creates the database and schema if
they do not exist**, applies the SQL scripts, loads demo data on the very first run, starts both servers and
opens <http://localhost:5173>. Press `Ctrl+C` to stop.

| Option | Effect |
|---|---|
| `-Prod` | Builds the web app and serves everything on <http://localhost:8000> |
| `-SetupOnly` | Prepare dependencies and database, then exit |
| `-DatabaseOnly` | Create or update the database only, then exit |
| `-Package` | Create the setup ZIP for another computer |
| `-Test` | Run the API tests on a separate `SocietyConnect_Test` database |
| `-NoBrowser` | Do not open the browser |
| `-AutoCommit` | Also commit file changes to the local git repository automatically |

Requirements: Windows 10/11, PostgreSQL 13 or newer, Python 3.11–3.13, Node.js 20.19+ or 22.12+. Missing
programs are installed with `winget`. The connection string lives in `SocietyConnect_API\.env`
(`DB_CONNECTION=Host=...;SearchPath=SocietyConnectMaster`). If that file is missing the script creates it and
asks for the database port and password.

## Move it to another computer

1. Here: double-click **`create-setup-package.bat`**. It creates a ZIP with the project and a copy of the
   current database in `SocietyConnect_Package`.
2. There: unblock and extract the ZIP, then double-click **`setup.bat`**. It installs what is missing, creates
   the database from the copy and runs the application. The database copy needs PostgreSQL of the same major
   version as here, or newer.

`setup-database.bat` creates only the database. The package contains private data; see
[the full guide](SocietyConnect_DOC/NEW_COMPUTER_SETUP.md).

## Demo accounts (development data only)

The sign-in screen offers these as **one-click demo accounts** (`DEMO_LOGIN` in `.env`).
Password for all: `Society@123` (`DEMO_PASSWORD` in `.env`).

| Role | Email |
|---|---|
| Super administrator | superadmin@societyconnect.local |
| Society administrator (Secretary) | admin@omkar.local |
| Committee member | committee@omkar.local |
| Resident (owner, B-204) | resident@omkar.local |
| Resident (tenant, B-305) | tenant@omkar.local |
| Security guard | guard@omkar.local |
| Second society administrator | admin@greenpark.local |

Set `SEED_DEMO=false` and a strong `ADMIN_PASSWORD` **before the first run** for a real installation.

## Architecture

```
React (Vite)  ──REST /api──▶  Django REST Framework  ──SELECT fn_…()──▶  PostgreSQL functions
  role based UI                 validation, JWT, files,                   permissions, scoping,
                                Razorpay, FCM                             workflows, audit log
```

All data access goes through PostgreSQL functions. The API contains no table queries and does not use the
Django ORM. Identifiers in the few generic functions come only from a registry table, and values are bound.

## Local git and auto-commit

The project is a local git repository. To commit changes automatically:

```powershell
powershell -ExecutionPolicy RemoteSigned -File scripts\auto-commit.ps1            # watch and commit
powershell -ExecutionPolicy RemoteSigned -File scripts\auto-commit.ps1 -Once      # commit now
```

Nothing is pushed anywhere. To publish to GitHub later, create an empty repository, run
`git remote add origin <url>`, then `git push -u origin main` (or add `-Push` to the script).
`.env` files are excluded from git.

## Integrations

| Integration | Without keys | To enable |
|---|---|---|
| Razorpay | Built-in **payment simulator** (development only) | `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET`, `RAZORPAY_WEBHOOK_SECRET` |
| Firebase Cloud Messaging | In-app notifications | `FIREBASE_CREDENTIALS_FILE` (API) and `VITE_FIREBASE_*` (web) |
| Cloudinary | Files stored in `SocietyConnect_API\media` | `CLOUDINARY_URL` |
| QR visitor passes | Built in | – |

The Razorpay, Firebase and Cloudinary connections have **not been tested against the live services**, because
no accounts or keys were available. Test them with your own test keys before relying on them.

## Documentation

- [Walkthrough guide with screenshots (Word)](SocietyConnect_DOC/SocietyConnect_User_Walkthrough.docx)
- [Walkthrough slide deck (PowerPoint)](SocietyConnect_DOC/SocietyConnect_Walkthrough.pptx)
- [Application screenshots](SocietyConnect_DOC/Walkthrough_Images/)
- [Setup and troubleshooting](SocietyConnect_DOC/SETUP.md)
- [User guide by role](SocietyConnect_DOC/USER_GUIDE.md)
- [API reference](SocietyConnect_DOC/API.md)
- [Database design](SocietyConnect_DOC/DATABASE.md)
- [Deployment](SocietyConnect_DOC/DEPLOYMENT.md)
