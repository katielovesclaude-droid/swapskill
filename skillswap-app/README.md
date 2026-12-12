# SkillSwap: real app

Students sign up with a college email, list skills, request sessions and swap, pay credits, or pay money. Stack: static site on **Vercel** + **Supabase** (accounts, database, email confirmation, AI function). No build step.

```
index.html                              the whole front end
schema.sql                              database, security rules, credit logic
supabase/functions/assess/index.ts      AI skill assessment (server side)
```

## Deploy in about 30 minutes

### 1. Create the backend (Supabase, free tier)
1. Sign up at supabase.com and create a project. Save the database password.
2. **SQL Editor > New query**, paste all of `schema.sql`, click **Run**.
3. **Authentication > Providers > Email**: turn on **Confirm email**.
4. **Authentication > URL Configuration**: set **Site URL** to your Vercel address once you have it (step 3).
5. **Project Settings > API**: copy the **Project URL** and the **anon public** key.

### 2. Connect the front end
Open `index.html` and replace the two values at the top of the script:
```js
const SUPABASE_URL = "https://xxxx.supabase.co";
const SUPABASE_ANON_KEY = "eyJ...";
```
The anon key is meant to be public. Your data is protected by the security rules in `schema.sql`.

### 3. Publish the site (Vercel, free tier)
Put this folder on GitHub, then in Vercel choose **Add New > Project**, import the repo and deploy (framework: *Other*, no build command). Or run `npx vercel` inside the folder. Copy the live address into Supabase **Site URL** (step 1.4).

### 4. Turn on AI assessment (optional)
```
npm i -g supabase
supabase login
supabase link --project-ref YOUR_PROJECT_REF
supabase secrets set ANTHROPIC_API_KEY=sk-ant-...
supabase functions deploy assess
```
Get the key at console.anthropic.com. Without it the app works and the "Verify with AI" button just shows an error.

### 5. Test
Sign up with a real college email, confirm the link, add skills, then sign up a second account (another email) and run a full session.

## How it stays safe
- Only `.edu`, `.ac.in` and `.edu.in` emails can sign up. Add more in the `allowed_domains` table.
- Emails are never exposed to other users. Only name, college, skills and ratings are visible.
- Credits, ratings and AI scores can't be edited from the browser. They only change through database functions.
- Credits move only after both people confirm, and not before the session starts, which stops fake sessions.
- Offline sessions must use a name in `approved_spaces`. Block and report are built in, and blocked users can't see each other.

## Before you invite people
- **Real payments:** the ₹ option records the price but doesn't charge anyone. Add Razorpay or UPI when you are ready, and take advice on fees and tax.
- **Legal pages:** add a privacy policy and terms. Students under 18 need extra care.
- **Moderation:** read the `reports` table (Table Editor) regularly.
- **Email limits:** Supabase's built-in email sender has low limits. Connect Resend or SendGrid (Authentication > SMTP) before a big launch.
- **AI costs:** each assessment calls the Anthropic API. Set a spend limit in the console.

## Getting your first users
Don't launch to everyone. Pick one college and 5 popular skills, personally invite 30 students who can teach (a coding club, a music society), then open it to the rest. A marketplace needs teachers first.
