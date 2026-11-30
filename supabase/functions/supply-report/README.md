The source of this function is deployed in Supabase (Edge Functions, `supply-report`).
It emails the supply request list to the administrators as an Excel file with three sheets
(not purchased, purchased, all). A database job named `supply-report` calls it at 09:00 Korea time
on the 1st and 16th of each month.
