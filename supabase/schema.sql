-- ============================================================
-- PCO WhatsApp Directory Opt-in — Schema de Supabase
-- Ejecutar en el SQL Editor de Supabase
-- ============================================================

-- Tabla principal: reflejo de personas de PCO + estado de opt-in
CREATE TABLE IF NOT EXISTS members (
  id                          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  pco_id                      TEXT UNIQUE NOT NULL,

  -- Datos del perfil (sincronizados desde PCO)
  first_name                  TEXT,
  last_name                   TEXT,
  email                       TEXT,
  phone                       TEXT,        -- Normalizado a E.164: +521234567890
  photo_url                   TEXT,
  household_name              TEXT,
  membership_type             TEXT,        -- "Miembro", "Pastor", etc.
  directory_status            TEXT DEFAULT 'inactive',  -- Valor nativo de PCO

  -- Control de opt-in vía WhatsApp
  whatsapp_optin_status       TEXT DEFAULT 'pending'
    CHECK (whatsapp_optin_status IN ('pending', 'approved', 'denied', 'removed')),
  whatsapp_optin_sent_at      TIMESTAMPTZ,
  whatsapp_optin_responded_at TIMESTAMPTZ,
  last_message_sent_at        TIMESTAMPTZ,

  -- Estado de conversación para el flujo multi-paso
  conversation_state          TEXT DEFAULT 'idle'
    CHECK (conversation_state IN (
      'idle',
      'awaiting_optin_response',
      'awaiting_update_response',
      'selecting_field',
      'collecting_first_name',
      'collecting_last_name',
      'collecting_phone',
      'collecting_email',
      'confirming_update'
    )),
  pending_update_field        TEXT,   -- Campo que se está actualizando
  pending_update_value        TEXT,   -- Valor nuevo pendiente de confirmación

  pco_synced_at               TIMESTAMPTZ,
  created_at                  TIMESTAMPTZ DEFAULT NOW(),
  updated_at                  TIMESTAMPTZ DEFAULT NOW()
);

-- Índices para búsquedas frecuentes
CREATE INDEX IF NOT EXISTS idx_members_pco_id          ON members(pco_id);
CREATE INDEX IF NOT EXISTS idx_members_phone           ON members(phone);
CREATE INDEX IF NOT EXISTS idx_members_optin_status    ON members(whatsapp_optin_status);
CREATE INDEX IF NOT EXISTS idx_members_conv_state      ON members(conversation_state);
CREATE INDEX IF NOT EXISTS idx_members_directory       ON members(directory_status);

-- Trigger: actualiza updated_at automáticamente
CREATE OR REPLACE FUNCTION update_updated_at_column()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_members_updated_at ON members;
CREATE TRIGGER trg_members_updated_at
  BEFORE UPDATE ON members
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- ============================================================
-- Historial de mensajes (entrantes y salientes)
-- ============================================================
CREATE TABLE IF NOT EXISTS message_log (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  member_id           UUID REFERENCES members(id) ON DELETE SET NULL,
  pco_id              TEXT,
  direction           TEXT NOT NULL CHECK (direction IN ('outbound', 'inbound')),
  message_type        TEXT CHECK (message_type IN ('template', 'freeform')),
  template_name       TEXT,
  message_body        TEXT,
  twilio_message_sid  TEXT,
  whatsapp_status     TEXT DEFAULT 'sent',
  created_at          TIMESTAMPTZ DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_message_log_member_id ON message_log(member_id);
CREATE INDEX IF NOT EXISTS idx_message_log_pco_id    ON message_log(pco_id);
CREATE INDEX IF NOT EXISTS idx_message_log_created   ON message_log(created_at DESC);

-- ============================================================
-- Actualizaciones de datos pendientes de aplicar en PCO
-- ============================================================
CREATE TABLE IF NOT EXISTS pending_updates (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  member_id   UUID REFERENCES members(id) ON DELETE CASCADE,
  pco_id      TEXT NOT NULL,
  field_name  TEXT NOT NULL CHECK (field_name IN ('first_name', 'last_name', 'phone', 'email')),
  old_value   TEXT,
  new_value   TEXT NOT NULL,
  status      TEXT DEFAULT 'pending' CHECK (status IN ('pending', 'applied', 'rejected')),
  created_at  TIMESTAMPTZ DEFAULT NOW(),
  applied_at  TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_pending_updates_status ON pending_updates(status);
CREATE INDEX IF NOT EXISTS idx_pending_updates_pco_id ON pending_updates(pco_id);

-- ============================================================
-- Vista útil para el dashboard / reportes
-- ============================================================
CREATE OR REPLACE VIEW directory_summary AS
SELECT
  m.pco_id,
  m.first_name,
  m.last_name,
  m.email,
  m.phone,
  m.household_name,
  m.membership_type,
  m.directory_status,
  m.whatsapp_optin_status,
  m.whatsapp_optin_sent_at,
  m.whatsapp_optin_responded_at,
  m.photo_url IS NOT NULL AS has_photo,
  m.conversation_state,
  m.pco_synced_at,
  (
    SELECT COUNT(*)
    FROM message_log ml
    WHERE ml.member_id = m.id
  ) AS total_messages
FROM members m
ORDER BY m.last_name, m.first_name;

-- ============================================================
-- Row Level Security (RLS) — ajustar según necesidades
-- ============================================================
ALTER TABLE members        ENABLE ROW LEVEL SECURITY;
ALTER TABLE message_log    ENABLE ROW LEVEL SECURITY;
ALTER TABLE pending_updates ENABLE ROW LEVEL SECURITY;

-- Política: el service_role (n8n) tiene acceso total
CREATE POLICY "service_role_all_members"
  ON members FOR ALL USING (auth.role() = 'service_role');
CREATE POLICY "service_role_all_messages"
  ON message_log FOR ALL USING (auth.role() = 'service_role');
CREATE POLICY "service_role_all_updates"
  ON pending_updates FOR ALL USING (auth.role() = 'service_role');
