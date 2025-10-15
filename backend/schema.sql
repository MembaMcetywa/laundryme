
CREATE EXTENSION IF NOT EXISTS citext;
CREATE EXTENSION IF NOT EXISTS pgcrypto;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'order_status') THEN
    CREATE TYPE order_status AS ENUM (
      'PENDING',
      'OFFERED',
      'ACCEPTED',
      'IN_PROGRESS',
      'READY_FOR_DELIVERY',
      'OUT_FOR_DELIVERY',
      'DELIVERED',
      'CANCELLED'
    );
  END IF;
END $$;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'offer_status') THEN
    CREATE TYPE offer_status AS ENUM ('SENT', 'ACCEPTED', 'DECLINED', 'EXPIRED');
  END IF;
END $$;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'actor_type') THEN
    CREATE TYPE actor_type  AS ENUM ('CUSTOMER', 'PARTNER', 'ADMIN', 'SYSTEM');
  END IF;
END $$;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'service_type') THEN
    CREATE TYPE service_type AS ENUM ('WASH_FOLD', 'DRY_CLEAN', 'IRONING');
  END IF;
END $$;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'unit_type') THEN
    CREATE TYPE unit_type AS ENUM ('KG', 'ITEM');
  END IF;
END $$;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'payment_provider') THEN
    CREATE TYPE payment_provider AS ENUM ('PAYFAST', 'STRIPE', 'MANUAL');
  END IF;
END $$;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'payment_status') THEN
    CREATE TYPE payment_status AS ENUM ('REQUIRES_PAYMENT', 'AUTHORIZED', 'CAPTURED', 'REFUNDED', 'FAILED');
  END IF;
END $$;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'payout_status') THEN
    CREATE TYPE payout_status AS ENUM ('PENDING', 'PAID', 'FAILED');
  END IF;
END $$;


CREATE TABLE IF NOT EXISTS regions (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name          TEXT NOT NULL,
  city          TEXT NOT NULL,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (city, name)
);

CREATE TABLE IF NOT EXISTS customers (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  full_name          TEXT NOT NULL,
  email              CITEXT UNIQUE NOT NULL,
  phone              TEXT,
  default_address_id UUID,
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS addresses (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id   UUID REFERENCES customers(id) ON DELETE SET NULL,
  line1         TEXT NOT NULL,
  line2         TEXT,
  suburb        TEXT,
  city          TEXT NOT NULL,
  region_id     UUID REFERENCES regions(id) ON DELETE SET NULL,
  postal_code   TEXT,
  lat           DOUBLE PRECISION,
  lng           DOUBLE PRECISION,
  place_id      TEXT,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);


DO $$ BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'fk_customers_default_address'
  ) THEN
    ALTER TABLE customers
      ADD CONSTRAINT fk_customers_default_address
      FOREIGN KEY (default_address_id) REFERENCES addresses(id) ON DELETE SET NULL;
  END IF;
END $$;


CREATE TABLE IF NOT EXISTS partners (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name             TEXT NOT NULL,
  email            CITEXT UNIQUE NOT NULL,
  phone            TEXT,
  address_id       UUID REFERENCES addresses(id) ON DELETE SET NULL,
  region_id        UUID NOT NULL REFERENCES regions(id) ON DELETE RESTRICT,
  active           BOOLEAN NOT NULL DEFAULT TRUE,
  service_capacity INTEGER NOT NULL DEFAULT 10 CHECK (service_capacity >= 0),
  rating           NUMERIC(3,2) DEFAULT 0.00 CHECK (rating >= 0 AND rating <= 5),
  last_assigned_at TIMESTAMPTZ,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_partners_region_active ON partners(region_id, active);
CREATE INDEX IF NOT EXISTS idx_partners_last_assigned ON partners(region_id, last_assigned_at);


CREATE TABLE IF NOT EXISTS partner_hours (
  partner_id   UUID REFERENCES partners(id) ON DELETE CASCADE,
  day_of_week  SMALLINT NOT NULL CHECK (day_of_week BETWEEN 0 AND 6),
  open_time    TIME NOT NULL,
  close_time   TIME NOT NULL,
  PRIMARY KEY (partner_id, day_of_week),
  CHECK (open_time < close_time)
);

CREATE TABLE IF NOT EXISTS partner_services (
  partner_id            UUID REFERENCES partners(id) ON DELETE CASCADE,
  service               service_type NOT NULL,
  base_price_cents      INTEGER NOT NULL DEFAULT 0 CHECK (base_price_cents >= 0),
  price_per_unit_cents  INTEGER NOT NULL DEFAULT 0 CHECK (price_per_unit_cents >= 0),
  unit                  unit_type NOT NULL DEFAULT 'KG',
  min_units             NUMERIC(6,2) NOT NULL DEFAULT 0.0 CHECK (min_units >= 0),
  turnaround_hours      INTEGER NOT NULL DEFAULT 24 CHECK (turnaround_hours > 0),
  PRIMARY KEY (partner_id, service)
);

CREATE TABLE IF NOT EXISTS orders (
  id                   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id          UUID NOT NULL REFERENCES customers(id) ON DELETE RESTRICT,
  partner_id           UUID REFERENCES partners(id) ON DELETE SET NULL,
  region_id            UUID NOT NULL REFERENCES regions(id) ON DELETE RESTRICT,
  pickup_address_id    UUID NOT NULL REFERENCES addresses(id) ON DELETE RESTRICT,
  delivery_address_id  UUID NOT NULL REFERENCES addresses(id) ON DELETE RESTRICT,
  status               order_status NOT NULL DEFAULT 'PENDING',
  currency             CHAR(3) NOT NULL DEFAULT 'ZAR',
  subtotal_cents       INTEGER NOT NULL DEFAULT 0 CHECK (subtotal_cents >= 0),
  delivery_fee_cents   INTEGER NOT NULL DEFAULT 0 CHECK (delivery_fee_cents >= 0),
  platform_fee_cents   INTEGER NOT NULL DEFAULT 0 CHECK (platform_fee_cents >= 0),
  total_cents          INTEGER NOT NULL DEFAULT 0 CHECK (total_cents >= 0),
  pickup_eta           TIMESTAMPTZ,
  delivered_at         TIMESTAMPTZ,
  created_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT currency_len CHECK (char_length(currency) = 3)
);

CREATE INDEX IF NOT EXISTS idx_orders_region_status ON orders(region_id, status);
CREATE INDEX IF NOT EXISTS idx_orders_customer ON orders(customer_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_orders_partner_active ON orders(partner_id, status);

CREATE INDEX IF NOT EXISTS idx_orders_open_by_region ON orders(region_id, created_at)
  WHERE status IN ('PENDING','OFFERED','ACCEPTED','IN_PROGRESS','READY_FOR_DELIVERY','OUT_FOR_DELIVERY');

CREATE TABLE IF NOT EXISTS order_items (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id     UUID NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  service      service_type NOT NULL,
  quantity     NUMERIC(8,2) NOT NULL DEFAULT 1.0 CHECK (quantity >= 0),
  unit         unit_type NOT NULL DEFAULT 'KG',
  price_cents  INTEGER NOT NULL DEFAULT 0 CHECK (price_cents >= 0)
);

CREATE TABLE IF NOT EXISTS order_events (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id     UUID NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  status       order_status NOT NULL,
  actor        actor_type NOT NULL,
  actor_id     UUID,
  note         TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_order_events_order_time ON order_events(order_id, created_at DESC);

CREATE TABLE IF NOT EXISTS order_offers (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id     UUID NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  partner_id   UUID NOT NULL REFERENCES partners(id) ON DELETE CASCADE,
  status       offer_status NOT NULL DEFAULT 'SENT',
  sent_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  responded_at TIMESTAMPTZ,
  UNIQUE (order_id, partner_id)
);

CREATE INDEX IF NOT EXISTS idx_offers_order_status ON order_offers(order_id, status);
CREATE INDEX IF NOT EXISTS idx_offers_partner_status ON order_offers(partner_id, status);
CREATE INDEX IF NOT EXISTS idx_offers_sent_at ON order_offers(order_id, sent_at);

CREATE TABLE IF NOT EXISTS payments (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id       UUID NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  provider       payment_provider NOT NULL,
  provider_ref   TEXT,
  status         payment_status NOT NULL DEFAULT 'REQUIRES_PAYMENT',
  amount_cents   INTEGER NOT NULL CHECK (amount_cents >= 0),
  fee_cents      INTEGER NOT NULL DEFAULT 0 CHECK (fee_cents >= 0),
  net_cents      INTEGER NOT NULL DEFAULT 0 CHECK (net_cents >= 0),
  paid_at        TIMESTAMPTZ,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_payment_per_order ON payments(order_id);

CREATE TABLE IF NOT EXISTS payouts (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  partner_id     UUID NOT NULL REFERENCES partners(id) ON DELETE RESTRICT,
  order_id       UUID NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  amount_cents   INTEGER NOT NULL CHECK (amount_cents >= 0),
  status         payout_status NOT NULL DEFAULT 'PENDING',
  paid_at        TIMESTAMPTZ,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_payout_per_order ON payouts(order_id);

CREATE OR REPLACE FUNCTION set_updated_at()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END$$;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_touch_regions') THEN
    CREATE TRIGGER trg_touch_regions     BEFORE UPDATE ON regions     FOR EACH ROW EXECUTE FUNCTION set_updated_at();
  END IF;
END $$;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_touch_customers') THEN
    CREATE TRIGGER trg_touch_customers   BEFORE UPDATE ON customers   FOR EACH ROW EXECUTE FUNCTION set_updated_at();
  END IF;
END $$;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_touch_addresses') THEN
    CREATE TRIGGER trg_touch_addresses   BEFORE UPDATE ON addresses   FOR EACH ROW EXECUTE FUNCTION set_updated_at();
  END IF;
END $$;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_touch_partners') THEN
    CREATE TRIGGER trg_touch_partners    BEFORE UPDATE ON partners    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
  END IF;
END $$;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_touch_orders') THEN
    CREATE TRIGGER trg_touch_orders      BEFORE UPDATE ON orders      FOR EACH ROW EXECUTE FUNCTION set_updated_at();
  END IF;
END $$;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_touch_payments') THEN
    CREATE TRIGGER trg_touch_payments    BEFORE UPDATE ON payments    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
  END IF;
END $$;

CREATE OR REPLACE VIEW partner_load AS
SELECT
  p.id                AS partner_id,
  p.region_id,
  COALESCE((
    SELECT count(1) FROM orders o
    WHERE o.partner_id = p.id
      AND o.status IN ('ACCEPTED','IN_PROGRESS','READY_FOR_DELIVERY','OUT_FOR_DELIVERY')
  ), 0)               AS active_orders,
  p.last_assigned_at
FROM partners p
WHERE p.active = TRUE;
