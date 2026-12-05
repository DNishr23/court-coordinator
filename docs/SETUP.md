# Setup: phase 1 (database)

About 45 minutes. You need a laptop with a terminal (PowerShell on Windows, Terminal on Mac).

## A. Accounts (15 min)

1. **GitHub.** Sign up at github.com. Create a new repository named `court-coordinator`.
   Make it **Public** (it's a portfolio piece; no names or tiers are in the code). Leave
   "Add a README" unticked: the project already has one.
2. **Supabase.** Sign up at supabase.com with "Continue with GitHub".
   Create a new project:
   - Name: `court-coordinator`
   - Database password: click **Generate**, then save it in your password manager. You need it in step 11.
   - Region: the US region closest to Houston
   - Plan: Free
3. **Project ID.** When the project opens, copy the ID from the browser address bar:
   `supabase.com/dashboard/project/<project-id>`.

## B. Put the code on GitHub (10 min)

4. Install **Git** (git-scm.com) and **Node.js 20 or later**, LTS version (nodejs.org).
   Check both in a new terminal:
   ```
   git --version
   node --version
   ```
5. Unzip `court-coordinator-phase1.zip` into a folder, for example `Documents\court-coordinator`.
   Open a terminal in that folder (`cd Documents\court-coordinator`).
6. Push it to GitHub. Replace `<your-username>`:
   ```
   git init
   git add .
   git commit -m "Phase 1: database schema, access rules, tests, import"
   git branch -M main
   git remote add origin https://github.com/<your-username>/court-coordinator.git
   git push -u origin main
   ```
   Sign in when Git asks.
7. On GitHub, open the repository's **Actions** tab. "Database tests" should run and turn green
   in about a minute. That's the 50 access-rule checks running on GitHub's machines.

## C. Create the database on Supabase (10 min)

Run these in the same folder:

8. Install the Supabase command-line tool into the project:
   ```
   npm install supabase --save-dev
   ```
9. Set up the Supabase config. Answer **N** to the VS Code and Deno questions:
   ```
   npx supabase init
   ```
   If it says the `supabase` folder already exists, that's fine: it only adds `config.toml`.
10. Log in. A browser window opens to approve:
    ```
    npx supabase login
    ```
11. Link this folder to your project, using the ID from step 3. Enter the database password from step 2:
    ```
    npx supabase link --project-ref <project-id>
    ```
12. Create the tables, rules and functions. Type **Y** when it lists the 3 migrations:
    ```
    npx supabase db push
    ```
13. Check it worked: in the Supabase dashboard open **Table Editor**. You should see `formats`
    (11 rows: badminton, pickleball, tennis ...), `groups`, `players`, `sessions`, `games` and the rest.
14. Save the config to GitHub:
    ```
    git add .
    git commit -m "Supabase config"
    git push
    ```

## D. Sign-in and your owner account (5 min)

15. Dashboard → **Authentication → Sign In / Providers**: check **Email** is enabled (it is by default).
16. Dashboard → **Authentication → Users → Add user → Create new user**: your email, a password,
    and tick **Auto Confirm User**. This is the group owner the import attaches to.

## E. Import (at switch-over, together)

17. Tell me when you're ready to switch. I'll export the latest live data and tiers from the
    current app and generate `import.sql`, with the cleaning report.
18. Dashboard → **SQL Editor → New query**: paste `import.sql`, click **Run**. It runs once and
    refuses a second time.

## Keep safe

- Never put the database password, the `service_role` key or `.env` files on GitHub.
  `.gitignore` already blocks `.env` and `import-data/`.
- The free project pauses after 7 days with no activity. If that happens, open the dashboard
  and click **Restore**; nothing is lost. The nightly pipeline (phase 3) will keep it awake.
- Lost the database password? Dashboard → **Project Settings → Database → Reset database password**,
  then run step 11 again.

## Send me

- The GitHub repository link. With it I can add phase 2 code to the repository directly.
- A screenshot of step 13 or any error message, if something didn't work.
