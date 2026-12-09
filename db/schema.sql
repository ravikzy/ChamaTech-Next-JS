-- ============================================================================
-- VIVATECH / CHAMATECH - BANCO COMPLETO PARA DESENVOLVIMENTO LOCAL
-- PostgreSQL + Better Auth
--
-- EXECUÇÃO:
--   1. Crie um banco vazio no PostgreSQL (ex.: vivatech).
--   2. Abra este arquivo no pgAdmin/psql conectado a esse banco.
--   3. Execute o arquivo INTEIRO de uma vez.
--
-- ATENÇÃO:
--   Este arquivo recria as 5 contas de teste no final. O TRUNCATE em "user"
--   CASCADE apaga usuários e todos os registros dependentes existentes.
--   Use somente em banco local/de desenvolvimento, nunca em produção.
--
-- CONTAS DE TESTE (senha: 12345678):
--   admin@vt.com     (admin)
--   cliente1@vt.com  (client)
--   cliente2@vt.com  (client)
--   tecnico1@vt.com  (technician, verificado e disponível)
--   tecnico2@vt.com  (technician, pendente e indisponível)
--
-- O schema Better Auth abaixo usa os nomes padrão PostgreSQL/camelCase.
-- Se o projeto tiver plugins/campos customizados adicionais no auth.ts,
-- esses campos também precisam existir no banco.
-- ============================================================================
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgcrypto;
-- ============================================================================
-- 1. TABELAS-BASE DO BETTER AUTH
-- ============================================================================
CREATE TABLE IF NOT EXISTS "user" (
  id text PRIMARY KEY,
  name text NOT NULL,
  email text NOT NULL UNIQUE,
  "emailVerified" boolean NOT NULL DEFAULT false,
  image text,
  "createdAt" timestamptz NOT NULL DEFAULT now(),
  "updatedAt" timestamptz NOT NULL DEFAULT now(),
  -- Campos customizados usados pela aplicação
  role text NOT NULL DEFAULT 'client',
  phone text,
  banned boolean NOT NULL DEFAULT false,
  "banReason" text,
  "banExpires" timestamptz,
  -- Preferências e aceite de termos
  terms_accepted boolean NOT NULL DEFAULT false,
  terms_accepted_at timestamptz,
  email_notifications boolean NOT NULL DEFAULT true
);
-- Compatibilidade caso a tabela user já exista de uma instalação anterior.
ALTER TABLE "user"
ADD COLUMN IF NOT EXISTS role text NOT NULL DEFAULT 'client';
ALTER TABLE "user"
ADD COLUMN IF NOT EXISTS phone text;
ALTER TABLE "user"
ADD COLUMN IF NOT EXISTS banned boolean NOT NULL DEFAULT false;
ALTER TABLE "user"
ADD COLUMN IF NOT EXISTS "banReason" text;
ALTER TABLE "user"
ADD COLUMN IF NOT EXISTS "banExpires" timestamptz;
ALTER TABLE "user"
ADD COLUMN IF NOT EXISTS terms_accepted boolean NOT NULL DEFAULT false;
ALTER TABLE "user"
ADD COLUMN IF NOT EXISTS terms_accepted_at timestamptz;
ALTER TABLE "user"
ADD COLUMN IF NOT EXISTS email_notifications boolean NOT NULL DEFAULT true;
CREATE TABLE IF NOT EXISTS session (
  id text PRIMARY KEY,
  "expiresAt" timestamptz NOT NULL,
  token text NOT NULL UNIQUE,
  "createdAt" timestamptz NOT NULL DEFAULT now(),
  "updatedAt" timestamptz NOT NULL DEFAULT now(),
  "ipAddress" text,
  "userAgent" text,
  "userId" text NOT NULL REFERENCES "user"(id) ON DELETE CASCADE,
  "impersonatedBy" text
);
CREATE INDEX IF NOT EXISTS idx_session_user_id ON session ("userId");
CREATE TABLE IF NOT EXISTS account (
  id text PRIMARY KEY,
  "accountId" text NOT NULL,
  "providerId" text NOT NULL,
  "userId" text NOT NULL REFERENCES "user"(id) ON DELETE CASCADE,
  "accessToken" text,
  "refreshToken" text,
  "idToken" text,
  "accessTokenExpiresAt" timestamptz,
  "refreshTokenExpiresAt" timestamptz,
  scope text,
  password text,
  "createdAt" timestamptz NOT NULL DEFAULT now(),
  "updatedAt" timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_account_user_id ON account ("userId");
CREATE UNIQUE INDEX IF NOT EXISTS idx_account_provider_account ON account ("providerId", "accountId");
CREATE TABLE IF NOT EXISTS verification (
  id text PRIMARY KEY,
  identifier text NOT NULL,
  value text NOT NULL,
  "expiresAt" timestamptz NOT NULL,
  "createdAt" timestamptz NOT NULL DEFAULT now(),
  "updatedAt" timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_verification_identifier ON verification (identifier);
-- ============================================================================
-- 2. LOGS ADMINISTRATIVOS E ENUMS
-- ============================================================================
CREATE TABLE IF NOT EXISTS admin_audit_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_id text NOT NULL REFERENCES "user"(id),
  action text NOT NULL,
  target_id text,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_admin_audit_created_at ON admin_audit_logs (created_at DESC);
DO $$ BEGIN CREATE TYPE service_status AS ENUM (
  'pending',
  'accepted',
  'en_route',
  'in_progress',
  'completed',
  'cancelled',
  'disputed'
);
EXCEPTION
WHEN duplicate_object THEN NULL;
END $$;
DO $$ BEGIN CREATE TYPE payment_status AS ENUM ('pending', 'paid', 'refunded', 'failed');
EXCEPTION
WHEN duplicate_object THEN NULL;
END $$;
DO $$ BEGIN CREATE TYPE media_type AS ENUM ('photo', 'video');
EXCEPTION
WHEN duplicate_object THEN NULL;
END $$;
DO $$ BEGIN CREATE TYPE dispute_status AS ENUM ('open', 'reviewing', 'resolved', 'dismissed');
EXCEPTION
WHEN duplicate_object THEN NULL;
END $$;
-- ============================================================================
-- 3. PERFIS, ESPECIALIDADES E RELACIONAMENTOS
-- ============================================================================
CREATE TABLE IF NOT EXISTS clients (
  user_id text PRIMARY KEY REFERENCES "user"(id) ON DELETE CASCADE,
  address text,
  latitude double precision,
  longitude double precision,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS technicians (
  user_id text PRIMARY KEY REFERENCES "user"(id) ON DELETE CASCADE,
  bio text,
  average_rating numeric(3, 2) NOT NULL DEFAULT 0,
  total_reviews integer NOT NULL DEFAULT 0,
  is_available boolean NOT NULL DEFAULT false,
  is_verified boolean NOT NULL DEFAULT false,
  address text,
  latitude double precision,
  longitude double precision,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_technicians_available ON technicians (is_available);
CREATE INDEX IF NOT EXISTS idx_technicians_location ON technicians (latitude, longitude);
CREATE TABLE IF NOT EXISTS specialties (
  id serial PRIMARY KEY,
  name text UNIQUE NOT NULL,
  slug text UNIQUE NOT NULL
);
CREATE TABLE IF NOT EXISTS technician_specialties (
  technician_id text REFERENCES technicians(user_id) ON DELETE CASCADE,
  specialty_id integer REFERENCES specialties(id) ON DELETE CASCADE,
  PRIMARY KEY (technician_id, specialty_id)
);
-- ============================================================================
-- 4. CHAMADOS / SERVIÇOS E MÍDIAS
-- ============================================================================
CREATE TABLE IF NOT EXISTS services (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  protocol text UNIQUE NOT NULL DEFAULT (
    'OS-' || to_char(now(), 'YYYY') || '-' || lpad((floor(random() * 999999))::text, 6, '0')
  ),
  client_id text NOT NULL REFERENCES clients(user_id),
  technician_id text REFERENCES technicians(user_id),
  specialty_id integer REFERENCES specialties(id),
  description text NOT NULL,
  status service_status NOT NULL DEFAULT 'pending',
  is_emergency boolean NOT NULL DEFAULT false,
  requested_at timestamptz NOT NULL DEFAULT now(),
  scheduled_at timestamptz,
  accepted_at timestamptz,
  completed_at timestamptz,
  price numeric(10, 2),
  platform_fee numeric(10, 2),
  address text,
  latitude double precision,
  longitude double precision
);
CREATE INDEX IF NOT EXISTS idx_services_client ON services (client_id);
CREATE INDEX IF NOT EXISTS idx_services_technician ON services (technician_id, status);
CREATE INDEX IF NOT EXISTS idx_services_status ON services (status);
CREATE INDEX IF NOT EXISTS idx_services_emergency ON services (is_emergency)
WHERE is_emergency = true;
CREATE TABLE IF NOT EXISTS service_media (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  service_id uuid NOT NULL REFERENCES services(id) ON DELETE CASCADE,
  url text NOT NULL,
  type media_type NOT NULL,
  uploaded_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS service_status_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  service_id uuid NOT NULL REFERENCES services(id) ON DELETE CASCADE,
  status service_status NOT NULL,
  changed_by text REFERENCES "user"(id),
  changed_at timestamptz NOT NULL DEFAULT now()
);
-- ============================================================================
-- 5. AVALIAÇÕES E DENÚNCIAS
-- ============================================================================
CREATE TABLE IF NOT EXISTS reviews (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  service_id uuid NOT NULL REFERENCES services(id),
  client_id text NOT NULL REFERENCES clients(user_id),
  technician_id text NOT NULL REFERENCES technicians(user_id),
  rating smallint NOT NULL CHECK (
    rating BETWEEN 1 AND 5
  ),
  comment text,
  tags text [] NOT NULL DEFAULT '{}',
  technician_reply text,
  replied_at timestamptz,
  is_hidden boolean NOT NULL DEFAULT false,
  hidden_by text REFERENCES "user"(id),
  hidden_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (service_id)
);
ALTER TABLE reviews
ADD COLUMN IF NOT EXISTS tags text [] NOT NULL DEFAULT '{}';
ALTER TABLE reviews
ADD COLUMN IF NOT EXISTS technician_reply text;
ALTER TABLE reviews
ADD COLUMN IF NOT EXISTS replied_at timestamptz;
ALTER TABLE reviews
ADD COLUMN IF NOT EXISTS is_hidden boolean NOT NULL DEFAULT false;
ALTER TABLE reviews
ADD COLUMN IF NOT EXISTS hidden_by text REFERENCES "user"(id);
ALTER TABLE reviews
ADD COLUMN IF NOT EXISTS hidden_at timestamptz;
CREATE INDEX IF NOT EXISTS idx_reviews_technician ON reviews (technician_id);
CREATE TABLE IF NOT EXISTS review_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  review_id uuid NOT NULL REFERENCES reviews(id) ON DELETE CASCADE,
  reporter_id text NOT NULL REFERENCES "user"(id) ON DELETE CASCADE,
  reason text NOT NULL CHECK (
    char_length(reason) BETWEEN 5 AND 500
  ),
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'resolved', 'dismissed')),
  reviewed_by text REFERENCES "user"(id),
  reviewed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (review_id, reporter_id)
);
CREATE INDEX IF NOT EXISTS idx_review_reports_open ON review_reports (created_at DESC)
WHERE status = 'open';
CREATE INDEX IF NOT EXISTS idx_reviews_public ON reviews (technician_id, created_at DESC)
WHERE is_hidden = false;
-- ============================================================================
-- 6. PAGAMENTOS, CHAT, DISPUTAS E NOTIFICAÇÕES
-- ============================================================================
CREATE TABLE IF NOT EXISTS payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  service_id uuid NOT NULL REFERENCES services(id),
  amount numeric(10, 2) NOT NULL,
  status payment_status NOT NULL DEFAULT 'pending',
  payment_method text,
  stripe_payment_intent_id text,
  stripe_transfer_id text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS chats (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  service_id uuid NOT NULL REFERENCES services(id) ON DELETE CASCADE,
  sender_id text NOT NULL REFERENCES "user"(id),
  receiver_id text NOT NULL REFERENCES "user"(id),
  message text NOT NULL,
  sent_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_chats_service ON chats (service_id, sent_at);
CREATE TABLE IF NOT EXISTS disputes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  service_id uuid NOT NULL REFERENCES services(id),
  opened_by text NOT NULL REFERENCES "user"(id),
  reason text NOT NULL,
  status dispute_status NOT NULL DEFAULT 'open',
  resolution_notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  resolved_at timestamptz
);
CREATE TABLE IF NOT EXISTS notifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id text NOT NULL REFERENCES "user"(id) ON DELETE CASCADE,
  title text NOT NULL,
  body text,
  href text,
  read boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE notifications
ADD COLUMN IF NOT EXISTS href text;
CREATE INDEX IF NOT EXISTS idx_notifications_user ON notifications (user_id, read);
-- ============================================================================
-- 7. ESPECIALIDADES PADRÃO
-- ============================================================================
INSERT INTO specialties (name, slug)
VALUES ('Hardware de computador', 'hardware'),
  ('Redes e Wi-Fi', 'redes'),
  ('Instalação de software', 'software'),
  ('Remoção de vírus e malware', 'seguranca'),
  ('Impressoras', 'impressoras'),
  ('Celulares e tablets', 'mobile'),
  ('TVs e smart home', 'smart-home') ON CONFLICT DO NOTHING;
-- ============================================================================
-- 8. CONTAS DE TESTE
-- ============================================================================
-- O TRUNCATE CASCADE é intencional: limpa os dados dependentes dos usuários.
-- As especialidades permanecem porque não dependem de "user".
TRUNCATE TABLE "user" CASCADE;
INSERT INTO "user" (
    id,
    name,
    email,
    "emailVerified",
    role,
    phone,
    banned
  )
VALUES (
    'u-admin',
    'Admin',
    'admin@vt.com',
    true,
    'admin',
    '(11) 90000-0000',
    false
  ),
  (
    'u-cliente1',
    'Cliente Um',
    'cliente1@vt.com',
    true,
    'client',
    '(11) 91111-1111',
    false
  ),
  (
    'u-cliente2',
    'Cliente Dois',
    'cliente2@vt.com',
    true,
    'client',
    '(11) 92222-2222',
    false
  ),
  (
    'u-tecnico1',
    'Técnico Um',
    'tecnico1@vt.com',
    true,
    'technician',
    '(11) 93333-3333',
    false
  ),
  (
    'u-tecnico2',
    'Técnico Dois',
    'tecnico2@vt.com',
    true,
    'technician',
    '(11) 94444-4444',
    false
  );
-- Hash fornecido no script original para a senha 12345678.
INSERT INTO account (
    id,
    "accountId",
    "providerId",
    "userId",
    password,
    "createdAt",
    "updatedAt"
  )
SELECT 'acc-' || id,
  id,
  'credential',
  id,
  'dcf63db3769cf2d9efee09b06802a002:2ce901f4e1d5022b6e46640e56e9216ff5d39a49b41b6c3d47324d53d5cc1704e92c2df3f01e788a5f3e5fc515f6a8968bc6dbafd2c069ddf231fbb942c61043',
  now(),
  now()
FROM "user";
INSERT INTO clients (user_id, address)
VALUES ('u-cliente1', 'Av. Paulista, 1000 - São Paulo'),
  ('u-cliente2', 'Rua Augusta, 500 - São Paulo');
INSERT INTO technicians (
    user_id,
    bio,
    is_available,
    is_verified,
    address,
    latitude,
    longitude
  )
VALUES (
    'u-tecnico1',
    'Especialista em hardware, redes e Wi-Fi. Atendimento rápido.',
    true,
    true,
    'Bela Vista - São Paulo',
    -23.5614,
    -46.6559
  ),
  (
    'u-tecnico2',
    'Instalação de software e remoção de vírus.',
    false,
    false,
    'Pinheiros - São Paulo',
    -23.5670,
    -46.7020
  );
INSERT INTO technician_specialties (technician_id, specialty_id)
SELECT 'u-tecnico1',
  id
FROM specialties
WHERE slug IN ('hardware', 'redes');
INSERT INTO technician_specialties (technician_id, specialty_id)
SELECT 'u-tecnico2',
  id
FROM specialties
WHERE slug IN ('software', 'seguranca');
-- ============================================================================
-- 9. CONFERÊNCIA FINAL
-- ============================================================================
COMMIT;
SELECT u.email,
  u.role,
  (a.password IS NOT NULL) AS tem_senha,
  CASE
    WHEN u.role = 'client' THEN EXISTS (
      SELECT 1
      FROM clients c
      WHERE c.user_id = u.id
    )
    WHEN u.role = 'technician' THEN EXISTS (
      SELECT 1
      FROM technicians t
      WHERE t.user_id = u.id
    )
    ELSE true
  END AS perfil_criado
FROM "user" u
  LEFT JOIN account a ON a."userId" = u.id
ORDER BY u.email;
