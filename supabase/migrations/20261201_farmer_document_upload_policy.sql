-- Chanho FPO: allow public farmer registration document uploads
-- Bucket: farmer-documents
-- This policy allows anonymous registration uploads while keeping the bucket private.
-- Downloads/reads remain controlled by the existing SELECT policies.

DROP POLICY IF EXISTS "Allow farmer document uploads" ON storage.objects;

CREATE POLICY "Allow farmer document uploads"
ON storage.objects
FOR INSERT
TO anon, authenticated
WITH CHECK (
  bucket_id = 'farmer-documents'
  AND (storage.foldername(name))[1] IN (
    'photo',
    'signature',
    'aadhar',
    'form',
    'land-record',
    'bank-passbook'
  )
);
