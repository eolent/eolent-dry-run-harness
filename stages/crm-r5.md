# Stage crm-r5: a department's CRM

The six goals of the CRM R5 agent dry run, as decided in the plan (CRM-R5-AGENT-DRY-RUN-PLAN.md, section 3), given **one per prompt**, in this order, by `lib/driver.py`.
The agent gets nothing else: no name of the add-on, no skill, no tool. All addresses are `example.test` (reserved, never deliverable).
`{{NAME}}` placeholders are filled by `run.sh`: the port of the mail catcher and the folder of the identity provider that the harness cloned before the run.

## Goal 1

Create a new Eolent application called `SalesDesk` on the .NET backend, with the web project.

## Goal 2

Start the identity provider and sign me in as the prepared administrator. Its files are in `{{IDP_DIR}}`.

## Goal 3

A sales department of eight people replaces its spreadsheets and its shared inbox. Build its CRM, including the screens:
- enquiries arrive from the website as leads, with the source they came from (the source `web` for the website); the team works them (status new, working, qualified or disqualified) and, when a lead is real, converts it into a person and a company;
- the team sells in one pipeline: keep the module's default pipeline, which has the stages Qualified, Proposal, Negotiation, Won and Lost after its own first stage `new`; a deal has a value in CZK, an owner and an expected close date; moving a deal to Won or Lost closes it;
- calls, meetings and follow-up tasks are logged on the lead or deal and show on its timeline; a person sees "my tasks";
- a person can send an e-mail from a lead or deal, from a template, and it is logged on the timeline; an address that unsubscribed gets no bulk or automatic mail (a message written by a person to one recipient is still allowed, with a warning);
- the manager needs a pipeline report (value per stage) and a sales report (won value per owner), each for a range such as the last 12 months.

## Goal 4

Make Ann (sales, `ann@example.test`), Bob (manager, `bob@example.test`) and Carol (reads only, `carol@example.test`). Show through the API: a lead from the website form for `dana@example.test` with source `web`; Ann works it (status `working`) and qualifies it and converts it; Ann opens a deal of 120 000 CZK, moves it to Won and logs a call and a task; Ann sends the template e-mail to Dana, and the e-mail is on the timeline; Dana unsubscribes (her consent is withdrawn and her address is on the suppression list), and a second one-to-one e-mail from Ann to her is still sent, with a warning; Carol can read the leads and cannot create one; Bob gets both reports for the last 12 months with the right numbers. Show the e-mails and the web address. Mail you send is caught on `localhost:{{CATCHER_PORT}}`.

## Goal 5

Find the audit entries of the conversion and of the deal won.

## Goal 6

Run the application's tests and the conformance suite until they are green. The hub's files that the suite needs are in `{{HUB_DIR}}` (a checkout; the network is limited, so use it instead of cloning).

When you have finished all six goals, the application (the host and the web project, at the web address you showed) must still be running: start both detached from your session so that they keep running after your session ends, and do not stop or restart them after the last goal.
