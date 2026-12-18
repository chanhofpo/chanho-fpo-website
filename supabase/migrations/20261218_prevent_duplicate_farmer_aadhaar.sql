-- Prevent duplicate farmer Aadhaar registrations, while allowing re-registration
-- when all previous records for that Aadhaar have status Rejected.
-- A transaction-scoped advisory lock prevents simultaneous duplicate submissions.

CREATE OR REPLACE FUNCTION public.prevent_duplicate_farmer_aadhaar()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_aadhaar text;
BEGIN
    v_aadhaar := regexp_replace(coalesce(NEW.aadhar_number, ''), '\D', '', 'g');

    IF v_aadhaar = '' THEN
        RETURN NEW;
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(v_aadhaar, 0));

    IF EXISTS (
        SELECT 1
        FROM public.farmer f
        WHERE regexp_replace(coalesce(f.aadhar_number, ''), '\D', '', 'g') = v_aadhaar
          AND lower(btrim(coalesce(f.status, ''))) <> 'rejected'
    ) THEN
        RAISE EXCEPTION 'इस Aadhaar नंबर से किसान का Registration पहले से मौजूद है। केवल Rejected आवेदन के बाद दोबारा Registration किया जा सकता है।'
            USING ERRCODE = '23505';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_prevent_duplicate_farmer_aadhaar ON public.farmer;

CREATE TRIGGER trg_prevent_duplicate_farmer_aadhaar
BEFORE INSERT ON public.farmer
FOR EACH ROW
EXECUTE FUNCTION public.prevent_duplicate_farmer_aadhaar();

NOTIFY pgrst, 'reload schema';
