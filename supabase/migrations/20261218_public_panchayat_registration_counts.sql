-- Public aggregate only: no farmer names, Aadhaar, mobile, or other personal details.
CREATE OR REPLACE FUNCTION public.get_public_panchayat_registration_counts()
RETURNS TABLE (
    block text,
    panchayat text,
    total_registrations bigint
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT
        INITCAP(LOWER(TRIM(f.block))) AS block,
        TRIM(f.panchayat) AS panchayat,
        COUNT(*)::bigint AS total_registrations
    FROM public.farmer AS f
    WHERE LOWER(TRIM(COALESCE(f.block, ''))) IN ('chanho', 'mandar')
      AND NULLIF(TRIM(COALESCE(f.panchayat, '')), '') IS NOT NULL
    GROUP BY LOWER(TRIM(f.block)), TRIM(f.panchayat)
    ORDER BY LOWER(TRIM(f.block)), TRIM(f.panchayat);
$$;

REVOKE ALL ON FUNCTION public.get_public_panchayat_registration_counts() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_panchayat_registration_counts() TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
