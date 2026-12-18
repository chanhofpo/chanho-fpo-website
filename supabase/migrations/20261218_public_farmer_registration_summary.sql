-- Public aggregate only. Never exposes farmer names, Aadhaar, or mobile numbers.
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
    COUNT(*) FILTER (WHERE LOWER(TRIM(COALESCE(status, ''))) IN ('pending','submitted','under review','under_review','in review','in_review'))::bigint,
    COUNT(*) FILTER (WHERE LOWER(TRIM(COALESCE(status, ''))) IN ('approved','verified','active'))::bigint,
    COUNT(*) FILTER (WHERE LOWER(TRIM(COALESCE(status, ''))) = 'rejected')::bigint
  FROM public.farmer;
$$;

REVOKE ALL ON FUNCTION public.get_public_farmer_registration_summary() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_farmer_registration_summary() TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
