-- CTU Moalboal AACCUP — the public reads through the published_* functions only
--
-- !! RUN ONLY AFTER THE NEW APP VERSION IS DEPLOYED !!
-- The older /api/drive-folder reads public.documents as an anonymous visitor, so running this
-- first breaks the public folder browser. The new version calls published_folder_document()
-- (added in 202612220001_security_hardening_2.sql). Safe to rerun.
--
-- Until now a published row could be read straight from its table with the public key, even
-- when the program or visit above it was still a draft, and with columns the site never shows.

begin;

-- ---------------------------------------------------------------------------
-- Anonymous visitors: no table access at all
-- ---------------------------------------------------------------------------

revoke all on table
	public.programs,
	public.visits,
	public.areas,
	public.documents,
	public.recommendations,
	public.content_blocks,
	public.program_blocks,
	public.profiles,
	public.area_members,
	public.revisions,
	public.publish_log,
	public.drive_sync_runs
from anon;

-- ---------------------------------------------------------------------------
-- Signed-in staff: only what their role's own policies give
-- ---------------------------------------------------------------------------

-- These applied to staff too, so an area chair or task force member could read every published
-- section and document, not just their own.
drop policy if exists "public read published areas" on public.areas;
drop policy if exists "public read published documents" on public.documents;
drop policy if exists "public read published visits" on public.visits;
drop policy if exists "public read published recommendations" on public.recommendations;

-- "public read programs" (published programs) stays: area chairs and task force members have no
-- other policy on programs, and the admin menu, dashboard and program pages read it.

commit;
