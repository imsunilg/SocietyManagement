# Set up SocietyConnect on another computer

Two steps: make a package on the current computer, then run one file on the new one.

| File | Use it on | What it does |
|---|---|---|
| `create-setup-package.bat` | Current computer | Puts the project and a copy of the current database into one ZIP |
| `setup.bat` | New computer | Installs what is missing, creates the database from the copy and runs the application |
| `setup-database.bat` | New computer | Creates only the database |
| `start.bat` | Either | Runs the application on later days |

## 1. On the current computer

Double-click **`create-setup-package.bat`**. The package appears in the `SocietyConnect_Package` folder:

```
SocietyConnect_Package\SocietyConnect_Setup_<date>_<time>.zip
```

It holds the database as it is at that moment, the uploaded files the database refers to and the project. Make
a new package whenever you want the other computer to receive newer data.

> **Treat a package as private.** It contains personal details, password hashes and the key that decrypts
> identity-proof numbers. Share it only with people who may see that data, and delete copies you no longer
> need. Git ignores new packages.
>
> One demo-data package, `SocietyConnect_Setup_20261130_002944.zip`, was deliberately added to the public git
> repository. Its data and encryption key are therefore public. Before storing real resident data, either on
> the computer it was made on or on one set up from it, start a new database with a new
> `FIELD_ENCRYPTION_KEY`, `SEED_DEMO=false` and new passwords. Changing the key alone makes already stored ID
> proof numbers unreadable.

## 2. On the new computer

Needs 64-bit Windows 10 or 11 and, for the first run, an internet connection.

1. Copy the ZIP to the new computer.
2. Right-click it, choose **Properties**, tick **Unblock** if the box is shown, and press **OK**.
3. Extract it to a short folder, for example `C:\SocietyConnect`.
4. Double-click **`setup.bat`**.

The script then:

1. Checks Python, Node.js and PostgreSQL and installs missing ones with `winget`. Installing PostgreSQL asks
   you first, asks you to choose a database password and needs administrator permission.
2. If PostgreSQL was already installed, asks for its port (usually `5432`) and the password of the
   `postgres` user.
3. Creates the database from the packaged copy, checks the row count of every table and adds the uploaded files.
4. Installs the application's packages, starts it and opens <http://localhost:5173>.

Sign in with the same accounts and passwords as on the current computer. Keep the window open while using the
application and press `Ctrl+C` to stop. Next time, double-click **`start.bat`**.

### Requirement: PostgreSQL version

The new computer needs the same major version of PostgreSQL as the current one, or a newer one.
`create-setup-package.bat` prints the required version, and it is also recorded in
`SocietyConnect_DB\snapshot\manifest.json` (`server_version`).

## What is copied and what is not

| Copied | Not copied (set again if you use it) |
|---|---|
| All tables, data, functions, views and triggers | The PostgreSQL password of the current computer |
| Uploaded files stored on this computer | The signing secret (a new one is generated; users sign in again) |
| The field encryption key | Razorpay keys |
| Demo account settings, administrator name and email, time zone | Cloudinary and Firebase settings and credential files |

Enter the items in the right-hand column in `SocietyConnect_API\.env` on the new computer. Cloudinary and
Firebase also need `requirements-optional.txt`; see [SETUP.md](SETUP.md).

## If the new computer already has a SocietyConnect database

It is **left unchanged**. To load the packaged copy instead, close the application and run this in a terminal:

```powershell
.\setup-database.bat -ReplaceDatabase
```

Type `REPLACE` when asked. The earlier database is renamed to `SocietyConnect_backup_<number>` and kept.

## Without a package

If the project is copied without the `SocietyConnect_DB\snapshot` folder (for example from git), `setup.bat`
creates a new database with demo data. Your current data is not included in that case.

## Problems

| Message | What to do |
|---|---|
| `... is not digitally signed` | Unblock the ZIP (step 2) and extract it again |
| `Cannot connect to PostgreSQL` | Check that the PostgreSQL service is running, then the port and password |
| `The database copy needs PostgreSQL 18 or newer` | Install that version, then run `setup.bat` again with its port |
| `... is missing or damaged. Copy the package again` | The ZIP did not copy completely |
| `Port 8000 / 5173 is already in use` | Close the earlier SocietyConnect window or the other program |
| `winget` is not recognised | Install Python 3.12, Node.js LTS and PostgreSQL yourself, then run `setup.bat` |
| A program was installed but is reported missing | Close the window and run `setup.bat` again |

This setup is for running the application on that computer. To publish it for other users, see
[DEPLOYMENT.md](DEPLOYMENT.md).
