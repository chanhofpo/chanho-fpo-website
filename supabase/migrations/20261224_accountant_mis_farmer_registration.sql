-- MIS-only farmer registration workflow.
-- This migration intentionally does not UPDATE, re-number, or re-verify any existing farmer row.
-- Apply only together with the coordinated dashboard changes and after reviewing the live schema.

ALTER TABLE public.farmer
  ADD COLUMN IF NOT EXISTS mis_registered_by_accountant_id text,
  ADD COLUMN IF NOT EXISTS mis_registered_by_accountant_name text,
  ADD COLUMN IF NOT EXISTS mis_payment_confirmed boolean,
  ADD COLUMN IF NOT EXISTS mis_payment_confirmed_at timestamptz;

COMMENT ON COLUMN public.farmer.mis_registered_by_accountant_id IS
  'Accountant ID that created this new MIS farmer registration; NULL for historical records.';
COMMENT ON COLUMN public.farmer.mis_registered_by_accountant_name IS
  'Accountant name captured at the time of this new MIS farmer registration.';
COMMENT ON COLUMN public.farmer.mis_payment_confirmed IS
  'Whether the registering Accountant confirmed receipt of membership payment for this MIS registration.';
COMMENT ON COLUMN public.farmer.mis_payment_confirmed_at IS
  'Timestamp when the registering Accountant confirmed membership payment.';

CREATE OR REPLACE FUNCTION public.cbms_accountant_mis_register_farmer(
    p_name text,
    p_father_name text,
    p_date_of_birth date,
    p_mobile text,
    p_gender text,
    p_village text,
    p_panchayat text,
    p_block text,
    p_district text,
    p_state text,
    p_crop text,
    p_land text,
    p_category text,
    p_address text,
    p_aadhar_number text,
    p_bank_name text,
    p_bank_branch text,
    p_account_number text,
    p_ifsc_code text,
    p_payment_mode text,
    p_photo_url text,
    p_signature_url text,
    p_aadhar_url text,
    p_form_url text,
    p_land_record_url text,
    p_bank_passbook_url text,
    p_utr_number text,
    p_joining_date date,
    p_payment_confirmed boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_accountant record;
    v_assignment record;
    v_farmer record;
    v_joining_date date;
    v_registration_year integer;
    v_next_number integer;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Accountant login required.' USING ERRCODE = '42501';
    END IF;

    SELECT a.accountant_id, a.name, a.status
      INTO v_accountant
      FROM public.accountants a
     WHERE a.auth_user_id = auth.uid()
       AND lower(btrim(coalesce(a.status, ''))) = 'active'
     LIMIT 1;

    IF v_accountant.accountant_id IS NULL THEN
        RAISE EXCEPTION 'Only an Active Accountant can register a farmer through MIS.'
          USING ERRCODE = '42501';
    END IF;

    IF p_payment_confirmed IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Confirm that the membership payment has been received before registration.'
          USING ERRCODE = '22023';
    END IF;

    IF NULLIF(btrim(p_bank_passbook_url), '') IS NULL THEN
        RAISE EXCEPTION 'Bank passbook upload is required.' USING ERRCODE = '22023';
    END IF;

    IF upper(btrim(coalesce(p_payment_mode, ''))) = 'UPI'
       AND NULLIF(btrim(p_utr_number), '') IS NULL THEN
        RAISE EXCEPTION 'UTR/Transaction Number is required for UPI payment.'
          USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.location_master lm
         WHERE lower(btrim(coalesce(lm.block, ''))) = lower(btrim(coalesce(p_block, '')))
           AND lower(btrim(coalesce(lm.panchayat, ''))) = lower(btrim(coalesce(p_panchayat, '')))
           AND lower(btrim(coalesce(lm.village, ''))) = lower(btrim(coalesce(p_village, '')))
           AND lower(btrim(coalesce(lm.status, 'active'))) = 'active'
    ) THEN
        RAISE EXCEPTION 'Selected Block, Panchayat and Village are not an active CBMS location.'
          USING ERRCODE = '22023';
    END IF;

    -- Area assignment is optional at registration time. If an Admin is assigned
    -- now, retain that relationship; otherwise keep admin_id NULL so the Officer
    -- queue is not blocked and a later Panchayat assignment can include this row.
    SELECT aa.admin_id, aa.block, aa.panchayat, aa.village
      INTO v_assignment
      FROM public.admin_area_assignments aa
     WHERE lower(btrim(coalesce(aa.block, ''))) = lower(btrim(coalesce(p_block, '')))
       AND lower(btrim(coalesce(aa.panchayat, ''))) = lower(btrim(coalesce(p_panchayat, '')))
       AND lower(btrim(coalesce(aa.village, ''))) = lower(btrim(coalesce(p_village, '')))
       AND lower(btrim(coalesce(aa.status, ''))) = 'active'
     LIMIT 1;

    v_joining_date := COALESCE(p_joining_date, CURRENT_DATE);
    v_registration_year := EXTRACT(YEAR FROM v_joining_date)::integer;

    -- Preserve the existing year-wise counter and reconcile it with the
    -- highest already-used number. Never reset or rewrite historical numbers.
    INSERT INTO public.farmer_registration_counters (registration_year, last_number)
    SELECT v_registration_year,
           COALESCE(MAX(substring(f.registration_no FROM '^CBMS/[0-9]{4}/([0-9]+)$')::integer), 0) + 1
      FROM public.farmer f
     WHERE f.registration_no ~ ('^CBMS/' || v_registration_year::text || '/[0-9]+$')
    ON CONFLICT (registration_year) DO UPDATE
       SET last_number =
         GREATEST(public.farmer_registration_counters.last_number, EXCLUDED.last_number - 1) + 1,
           updated_at = now()
    RETURNING last_number INTO v_next_number;

    INSERT INTO public.farmer (
        registration_no, joining_date,
        name, father_name, date_of_birth, mobile, gender,
        village, panchayat, block, district, state,
        crop, land, category, address, status, aadhar_number,
        bank_name, bank_branch, account_number, ifsc_code, payment_mode,
        photo_url, signature_url, aadhar_url, form_url, land_record_url,
        bank_passbook_url, utr_number,
        admin_id, registered_at,
        mis_registered_by_accountant_id, mis_registered_by_accountant_name,
        mis_payment_confirmed, mis_payment_confirmed_at
    )
    VALUES (
        'CBMS/' || v_registration_year::text || '/' || lpad(v_next_number::text, 3, '0'),
        v_joining_date,
        p_name, p_father_name, p_date_of_birth, p_mobile, p_gender,
        p_village, p_panchayat, p_block, p_district, p_state,
        p_crop, p_land, p_category, p_address, 'Pending Officer Approval', p_aadhar_number,
        p_bank_name, p_bank_branch, p_account_number, p_ifsc_code, p_payment_mode,
        p_photo_url, p_signature_url, p_aadhar_url, p_form_url, p_land_record_url,
        p_bank_passbook_url, NULLIF(btrim(p_utr_number), ''),
        v_assignment.admin_id, now(),
        v_accountant.accountant_id::text, v_accountant.name,
        true, now()
    )
    RETURNING * INTO v_farmer;

    RETURN jsonb_build_object(
        'success', true,
        'registration_no', v_farmer.registration_no,
        'status', v_farmer.status,
        'admin_id', v_farmer.admin_id,
        'panchayat', v_farmer.panchayat,
        'village', v_farmer.village,
        'block', v_farmer.block,
        'accountant_id', v_accountant.accountant_id,
        'accountant_name', v_accountant.name,
        'payment_confirmed', true,
        'payment_confirmed_at', v_farmer.mis_payment_confirmed_at
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.cbms_accountant_mis_register_farmer(text,text,date,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,date,boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cbms_accountant_mis_register_farmer(text,text,date,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,date,boolean) TO authenticated;

-- Retire the legacy public/Admin/BC registration RPC signatures. The new
-- Accountant-only MIS RPC above is the only registration entry point after
-- the coordinated UI migration is deployed.
-- Revoke every overload, including older signatures that may still be callable.
DO $register_rpc$
DECLARE
    fn record;
BEGIN
    FOR fn IN
        SELECT p.oid::regprocedure AS signature
          FROM pg_proc p
          JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname = 'register_farmer_auto'
           AND p.prokind = 'f'
    LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', fn.signature);
    END LOOP;
END;
$register_rpc$;


-- Admins can read every farmer in their currently assigned Panchayat(s),
-- including MIS records created before the Panchayat was assigned. Historical
-- farmer rows and their admin_id/status values are not modified.
CREATE OR REPLACE FUNCTION public.cbms_admin_farmer_list()
RETURNS SETOF public.farmer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT EXISTS (
        SELECT 1
          FROM public.admins a
         WHERE a.auth_user_id = auth.uid()
           AND lower(btrim(coalesce(a.status, ''))) = 'active'
    ) THEN
        RAISE EXCEPTION 'Active Admin login required.' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT f.*
      FROM public.farmer f
     WHERE EXISTS (
        SELECT 1
          FROM public.admins a
          LEFT JOIN public.admin_area_assignments aa
            ON aa.admin_id = a.admin_id
           AND lower(btrim(coalesce(aa.status, ''))) = 'active'
         WHERE a.auth_user_id = auth.uid()
           AND lower(btrim(coalesce(a.status, ''))) = 'active'
           AND aa.admin_id IS NOT NULL
           AND lower(btrim(coalesce(aa.block, ''))) = lower(btrim(coalesce(f.block, '')))
           AND lower(btrim(coalesce(aa.panchayat, ''))) = lower(btrim(coalesce(f.panchayat, '')))
     )
     ORDER BY f.registered_at DESC NULLS LAST;
END;
$function$;

REVOKE ALL ON FUNCTION public.cbms_admin_farmer_list() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cbms_admin_farmer_list() TO authenticated;

-- Block Coordinators get a read-only list for their entire assigned Block.
-- to_jsonb keeps the check compatible with the existing blocks array without
-- requiring a particular SQL array/JSON representation.
CREATE OR REPLACE FUNCTION public.cbms_coordinator_block_farmer_list(p_block text)
RETURNS SETOF public.farmer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NULLIF(btrim(p_block), '') IS NULL OR NOT EXISTS (
        SELECT 1
          FROM public.block_coordinators bc
         WHERE bc.auth_user_id = auth.uid()
           AND lower(btrim(coalesce(bc.status, ''))) = 'active'
           AND (
                lower(btrim(coalesce(bc.primary_block, ''))) = lower(btrim(p_block))
                OR lower(btrim(coalesce(bc.block, ''))) = lower(btrim(p_block))
           )
    ) THEN
        RAISE EXCEPTION 'This Block is not assigned to the active Block Coordinator.'
          USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT f.*
      FROM public.farmer f
     WHERE lower(btrim(coalesce(f.block, ''))) = lower(btrim(p_block))
     ORDER BY f.registered_at DESC NULLS LAST;
END;
$function$;

REVOKE ALL ON FUNCTION public.cbms_coordinator_block_farmer_list(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cbms_coordinator_block_farmer_list(text) TO authenticated;


-- Farmer documents can now be uploaded only by an active Accountant session.
-- This closes the anonymous upload path previously used by public registration.
DROP POLICY IF EXISTS "Allow farmer document uploads" ON storage.objects;
DROP POLICY IF EXISTS "CBMS farmer registration upload" ON storage.objects;

-- Keep the general staff upload permission for non-registration documents,
-- but exclude all farmer-registration document folders. RLS policies are
-- permissive (OR), so this restriction is necessary alongside the Accountant
-- policy below; otherwise the older broad staff policy would bypass it.
DROP POLICY IF EXISTS "CBMS staff upload documents" ON storage.objects;
DROP POLICY IF EXISTS "CBMS staff upload non-registration documents" ON storage.objects;
CREATE POLICY "CBMS staff upload non-registration documents"
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'farmer-documents'
  AND cbms_is_active_staff()
  AND (storage.foldername(name))[1] NOT IN (
    'photo','signature','aadhar','form','land-record','bank-passbook','farmer-registration'
  )
);

DROP POLICY IF EXISTS "Allow active Accountant farmer document uploads" ON storage.objects;
CREATE POLICY "Allow active Accountant farmer document uploads"
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'farmer-documents'
  AND (storage.foldername(name))[1] IN (
    'photo','signature','aadhar','form','land-record','bank-passbook'
  )
  AND EXISTS (
    SELECT 1
      FROM public.accountants a
     WHERE a.auth_user_id = auth.uid()
       AND lower(btrim(coalesce(a.status, ''))) = 'active'
  )
);


-- Scope authenticated staff document reads to the farmer rows they are allowed
-- to view. Officer and Accountant retain full farmer-document access; Admin
-- is limited to assigned Panchayat(s), and Block Coordinator to assigned Block.
CREATE OR REPLACE FUNCTION public.cbms_can_read_farmer_document(p_name text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
    SELECT
      COALESCE(public.cbms_is_active_officer(), false)
      OR COALESCE(public.cbms_is_active_accountant(), false)
      OR EXISTS (
        SELECT 1
          FROM public.farmer f
         WHERE p_name IS NOT NULL
           AND (
             COALESCE(f.photo_url, '') = p_name OR right(COALESCE(f.photo_url, ''), length(p_name)) = p_name
             OR COALESCE(f.signature_url, '') = p_name OR right(COALESCE(f.signature_url, ''), length(p_name)) = p_name
             OR COALESCE(f.aadhar_url, '') = p_name OR right(COALESCE(f.aadhar_url, ''), length(p_name)) = p_name
             OR COALESCE(f.form_url, '') = p_name OR right(COALESCE(f.form_url, ''), length(p_name)) = p_name
             OR COALESCE(f.land_record_url, '') = p_name OR right(COALESCE(f.land_record_url, ''), length(p_name)) = p_name
             OR COALESCE(f.bank_passbook_url, '') = p_name OR right(COALESCE(f.bank_passbook_url, ''), length(p_name)) = p_name
           )
           AND (
             EXISTS (
               SELECT 1
                 FROM public.admins a
                 JOIN public.admin_area_assignments aa ON aa.admin_id = a.admin_id
                WHERE a.auth_user_id = auth.uid()
                  AND lower(btrim(coalesce(a.status, ''))) = 'active'
                  AND lower(btrim(coalesce(aa.status, ''))) = 'active'
                  AND lower(btrim(coalesce(aa.block, ''))) = lower(btrim(coalesce(f.block, '')))
                  AND lower(btrim(coalesce(aa.panchayat, ''))) = lower(btrim(coalesce(f.panchayat, '')))
             )
             OR EXISTS (
               SELECT 1
                 FROM public.block_coordinators bc
                WHERE bc.auth_user_id = auth.uid()
                  AND lower(btrim(coalesce(bc.status, ''))) = 'active'
                  AND (
                    lower(btrim(coalesce(bc.primary_block, ''))) = lower(btrim(coalesce(f.block, '')))
                    OR lower(btrim(coalesce(bc.block, ''))) = lower(btrim(coalesce(f.block, '')))
                  )
             )
           )
      );
$function$;

REVOKE ALL ON FUNCTION public.cbms_can_read_farmer_document(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cbms_can_read_farmer_document(text) TO authenticated;

DROP POLICY IF EXISTS "CBMS staff secure document access" ON storage.objects;
DROP POLICY IF EXISTS "CBMS scoped staff farmer document access" ON storage.objects;
CREATE POLICY "CBMS scoped staff farmer document access"
ON storage.objects
FOR SELECT
TO authenticated
USING (
  bucket_id = 'farmer-documents'
  AND public.cbms_can_read_farmer_document(name)
);

-- Prevent Admin / Block Coordinator sessions from changing historical or new
-- farmer verification stages. Officer remains the only role allowed to make
-- a status decision. This is an UPDATE guard; no existing row is rewritten.
CREATE OR REPLACE FUNCTION public.cbms_guard_farmer_status_changes()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
    IF (
        to_jsonb(NEW)->'status' IS DISTINCT FROM to_jsonb(OLD)->'status'
        OR to_jsonb(NEW)->'admin_verified_at' IS DISTINCT FROM to_jsonb(OLD)->'admin_verified_at'
        OR to_jsonb(NEW)->'admin_verified_by' IS DISTINCT FROM to_jsonb(OLD)->'admin_verified_by'
        OR to_jsonb(NEW)->'admin_rejection_reason' IS DISTINCT FROM to_jsonb(OLD)->'admin_rejection_reason'
        OR to_jsonb(NEW)->'block_coordinator_verified_at' IS DISTINCT FROM to_jsonb(OLD)->'block_coordinator_verified_at'
        OR to_jsonb(NEW)->'block_coordinator_verified_by' IS DISTINCT FROM to_jsonb(OLD)->'block_coordinator_verified_by'
        OR to_jsonb(NEW)->'officer_decision_at' IS DISTINCT FROM to_jsonb(OLD)->'officer_decision_at'
        OR to_jsonb(NEW)->'officer_decision_by' IS DISTINCT FROM to_jsonb(OLD)->'officer_decision_by'
        OR to_jsonb(NEW)->'officer_rejection_reason' IS DISTINCT FROM to_jsonb(OLD)->'officer_rejection_reason'
    ) AND NOT EXISTS (
        SELECT 1
          FROM public.officers o
         WHERE o.auth_user_id = auth.uid()
           AND lower(btrim(coalesce(o.status, ''))) = 'active'
    ) THEN
        RAISE EXCEPTION 'Only an Active Officer can change farmer verification status.'
          USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_cbms_guard_farmer_status_changes ON public.farmer;
CREATE TRIGGER trg_cbms_guard_farmer_status_changes
BEFORE UPDATE ON public.farmer
FOR EACH ROW
EXECUTE FUNCTION public.cbms_guard_farmer_status_changes();

-- Retire legacy Block Coordinator farmer-registration and verification RPCs.
-- Their exact parameter lists are not needed: revoke every public overload.
DO $block$
DECLARE
    fn record;
BEGIN
    FOR fn IN
        SELECT p.oid::regprocedure AS signature
          FROM pg_proc p
          JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname IN ('cbms_block_register_farmer', 'cbms_block_verify_farmer')
    LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', fn.signature);
    END LOOP;
END;
$block$;


-- Officer can make the final decision directly on legacy pending records too.
-- This avoids forcing old farmers through Admin/Coordinator verification again.
CREATE OR REPLACE FUNCTION public.cbms_officer_farmer_decision_direct(
    p_registration_no text,
    p_decision text,
    p_rejection_reason text,
    p_officer_id text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_officer_id text;
    v_farmer record;
    v_decision text := lower(btrim(coalesce(p_decision, '')));
BEGIN
    SELECT o.officer_id::text
      INTO v_officer_id
      FROM public.officers o
     WHERE o.auth_user_id = auth.uid()
       AND lower(btrim(coalesce(o.status, ''))) = 'active'
     LIMIT 1;

    IF v_officer_id IS NULL THEN
        RAISE EXCEPTION 'Only an Active Officer can decide farmer applications.'
          USING ERRCODE = '42501';
    END IF;

    IF p_officer_id IS NOT NULL AND btrim(p_officer_id) <> v_officer_id THEN
        RAISE EXCEPTION 'Officer ID does not match the authenticated Officer.'
          USING ERRCODE = '42501';
    END IF;

    IF NULLIF(btrim(p_registration_no), '') IS NULL
       OR v_decision NOT IN ('approved', 'rejected') THEN
        RAISE EXCEPTION 'Invalid farmer decision request.' USING ERRCODE = '22023';
    END IF;

    IF v_decision = 'rejected' AND NULLIF(btrim(p_rejection_reason), '') IS NULL THEN
        RAISE EXCEPTION 'Rejection reason is required.' USING ERRCODE = '22023';
    END IF;

    UPDATE public.farmer f
       SET status = CASE WHEN v_decision = 'approved' THEN 'Approved' ELSE 'Rejected by Officer' END,
           officer_decision_at = now(),
           officer_decision_by = v_officer_id,
           officer_rejection_reason = CASE WHEN v_decision = 'rejected' THEN btrim(p_rejection_reason) ELSE NULL END
     WHERE f.registration_no = btrim(p_registration_no)
       AND lower(btrim(coalesce(f.status, ''))) IN (
            'pending admin verification',
            'pending block coordinator verification',
            'pending officer approval',
            'verified'
       )
    RETURNING f.* INTO v_farmer;

    IF v_farmer.registration_no IS NULL THEN
        RAISE EXCEPTION 'Farmer record not found or is not awaiting Officer decision.'
          USING ERRCODE = 'P0002';
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'registration_no', v_farmer.registration_no,
        'status', v_farmer.status,
        'officer_decision_at', v_farmer.officer_decision_at,
        'officer_decision_by', v_farmer.officer_decision_by
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.cbms_officer_farmer_decision_direct(text,text,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cbms_officer_farmer_decision_direct(text,text,text,text) TO authenticated;


-- Enforce Accountant-only creation at the table boundary as well. This prevents
-- anonymous, Admin, or Block Coordinator clients from inserting farmer rows
-- through any alternate REST/RPC path. The MIS RPC runs with the Accountant's
-- auth.uid() and therefore passes this guard.
CREATE OR REPLACE FUNCTION public.cbms_guard_farmer_inserts()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_accountant record;
BEGIN
    SELECT a.accountant_id, a.name
      INTO v_accountant
      FROM public.accountants a
     WHERE a.auth_user_id = auth.uid()
       AND lower(btrim(coalesce(a.status, ''))) = 'active'
     LIMIT 1;

    IF auth.uid() IS NULL OR v_accountant.accountant_id IS NULL THEN
        RAISE EXCEPTION 'Only an Active Accountant can create a farmer registration through MIS.'
          USING ERRCODE = '42501';
    END IF;

    IF NEW.status IS DISTINCT FROM 'Pending Officer Approval'
       OR NEW.mis_payment_confirmed IS DISTINCT FROM true
       OR NEW.mis_registered_by_accountant_id IS DISTINCT FROM v_accountant.accountant_id::text THEN
        RAISE EXCEPTION 'Farmer rows must be created through the payment-confirmed Accountant MIS workflow.'
          USING ERRCODE = '42501';
    END IF;

    NEW.mis_registered_by_accountant_name := v_accountant.name;
    NEW.mis_payment_confirmed_at := COALESCE(NEW.mis_payment_confirmed_at, now());
    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_cbms_guard_farmer_inserts ON public.farmer;
CREATE TRIGGER trg_cbms_guard_farmer_inserts
BEFORE INSERT ON public.farmer
FOR EACH ROW
EXECUTE FUNCTION public.cbms_guard_farmer_inserts();


-- Block Coordinators are strictly read-only for farmer records. This guard
-- also protects against direct REST updates and SECURITY DEFINER edit RPCs.
CREATE OR REPLACE FUNCTION public.cbms_guard_block_coordinator_farmer_updates()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
    IF auth.uid() IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM public.block_coordinators bc
             WHERE bc.auth_user_id = auth.uid()
               AND lower(btrim(coalesce(bc.status, ''))) = 'active'
       )
       AND NOT EXISTS (
            SELECT 1
              FROM public.officers o
             WHERE o.auth_user_id = auth.uid()
               AND lower(btrim(coalesce(o.status, ''))) = 'active'
       ) THEN
        RAISE EXCEPTION 'Block Coordinator farmer data access is read-only.'
          USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_cbms_guard_block_coordinator_farmer_updates ON public.farmer;
CREATE TRIGGER trg_cbms_guard_block_coordinator_farmer_updates
BEFORE UPDATE ON public.farmer
FOR EACH ROW
EXECUTE FUNCTION public.cbms_guard_block_coordinator_farmer_updates();

-- Retire every legacy Block Coordinator farmer-edit RPC overload.
DO $block_edit_rpc$
DECLARE
    fn record;
BEGIN
    FOR fn IN
        SELECT p.oid::regprocedure AS signature
          FROM pg_proc p
          JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname = 'cbms_block_update_farmer'
           AND p.prokind = 'f'
    LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', fn.signature);
    END LOOP;
END;
$block_edit_rpc$;

NOTIFY pgrst, 'reload schema';
