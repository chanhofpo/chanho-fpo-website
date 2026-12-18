-- Prevent the same farmer Aadhaar from being registered more than once.
-- The transaction-scoped advisory lock also prevents two simultaneous submissions
-- with the same Aadhaar from passing the duplicate check together.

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
    ) THEN
        RAISE EXCEPTION 'इस Aadhaar नंबर से किसान का Registration पहले से हो चुका है। दोबारा Registration नहीं किया जा सकता।'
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
