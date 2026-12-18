-- Public aggregate only. Never exposes farmer names, Aadhaar, or mobile numbers.
-- Count status values such as "Pending Admin Verification" as Pending.
CREATE OR REPLACE FUNCTION public.get_public_farmer_registration_summary()
RETURNS TABLE (
  total_registrations bigint,
  pending_registrations bigint,
  approved_registrations bigint,
  rejected_registrations bigint
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    COUNT(*)::bigint,
    COUNT(*) FILTER (
      WHERE LOWER(TRIM(COALESCE(status, ''))) LIKE 'pending%'
    )::bigint,
    COUNT(*) FILTER (
      WHERE LOWER(TRIM(COALESCE(status, ''))) LIKE 'approved%'
         OR LOWER(TRIM(COALESCE(status, ''))) = 'verified'
    )::bigint,
    COUNT(*) FILTER (
      WHERE LOWER(TRIM(COALESCE(status, ''))) LIKE 'rejected%'
    )::bigint
  FROM public.farmer;
$$;

REVOKE ALL ON FUNCTION public.get_public_farmer_registration_summary() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_farmer_registration_summary() TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
