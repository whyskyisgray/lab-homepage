# Plant Bioinformatics Lab homepage

Website of the Plant Bioinformatics Lab, Department of Applied Plant Sciences, Kangwon National University.

- `index.html` is the whole site: public pages (Home, Research, Members, Publications) and member pages (supply requests, shared calendar, admin).
- Accounts and data are stored in Supabase. `supabase/schema.sql` creates the tables and access rules. Run it once in the Supabase SQL Editor.
- New accounts wait for approval by an administrator. To make the first administrator, sign up on the site and then run in the SQL Editor:

```sql
update public.profiles set role = 'admin', status = 'approved' where email = 'saehyun.lee@kangwon.ac.kr';
```
