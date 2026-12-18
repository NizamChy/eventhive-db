-- EventHive · schema.sql
-- Database: PostgreSQL
-- Creates the three EventHive tables with their keys, constraints and triggers.
-- Run this once in an empty database before loading data or running queries.sql.

-- ---------------------------------------------------------------------------
-- Users: attendees and organizers. Both roles can book tickets.
-- ---------------------------------------------------------------------------
CREATE TABLE users (
    id         INTEGER      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name       VARCHAR(100) NOT NULL,
    email      VARCHAR(255) NOT NULL UNIQUE,
    password   VARCHAR(255) NOT NULL,                       -- hashed, never plain text
    role       VARCHAR(20)  NOT NULL DEFAULT 'attendee'
               CHECK (role IN ('attendee', 'organizer')),
    created_at TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

-- ---------------------------------------------------------------------------
-- Events: each event belongs to one organizer. Titles are not unique.
-- ---------------------------------------------------------------------------
CREATE TABLE events (
    id              INTEGER       GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    title           VARCHAR(150)  NOT NULL,
    description     TEXT          NOT NULL,
    category        VARCHAR(50)   NOT NULL,
    date            TIMESTAMPTZ   NOT NULL,                 -- start date and time
    location        VARCHAR(150)  NOT NULL,
    total_seats     INTEGER       NOT NULL CHECK (total_seats > 0),
    available_seats INTEGER       NOT NULL,                 -- defaults to total_seats (trigger below)
    price           NUMERIC(10,2) NOT NULL CHECK (price >= 0),
    organizer_id    INTEGER       NOT NULL REFERENCES users (id),
    created_at      TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    CONSTRAINT events_available_seats_range
        CHECK (available_seats BETWEEN 0 AND total_seats)
);

-- ---------------------------------------------------------------------------
-- Bookings: links users and events (attendance is M:N through this table).
-- ---------------------------------------------------------------------------
CREATE TABLE bookings (
    id             INTEGER       GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    event_id       INTEGER       NOT NULL REFERENCES events (id),
    attendee_id    INTEGER       NOT NULL REFERENCES users (id),
    tickets_booked INTEGER       NOT NULL CHECK (tickets_booked >= 1),
    total_price    NUMERIC(10,2) NOT NULL CHECK (total_price >= 0),  -- price snapshot at booking time
    status         VARCHAR(20)   NOT NULL DEFAULT 'confirmed'
                   CHECK (status IN ('confirmed', 'cancelled')),
    created_at     TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    updated_at     TIMESTAMPTZ   NOT NULL DEFAULT NOW()
);

-- Indexes for the foreign keys (PostgreSQL does not create them automatically).
CREATE INDEX idx_events_organizer_id  ON events (organizer_id);
CREATE INDEX idx_bookings_event_id    ON bookings (event_id);
CREATE INDEX idx_bookings_attendee_id ON bookings (attendee_id);

-- ---------------------------------------------------------------------------
-- Trigger: refresh updated_at whenever a row changes.
-- ---------------------------------------------------------------------------
CREATE FUNCTION set_updated_at() RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at := NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER users_set_updated_at    BEFORE UPDATE ON users    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER events_set_updated_at   BEFORE UPDATE ON events   FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER bookings_set_updated_at BEFORE UPDATE ON bookings FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ---------------------------------------------------------------------------
-- Trigger: a new event starts with all seats available.
-- If available_seats is not given, it is copied from total_seats.
-- ---------------------------------------------------------------------------
CREATE FUNCTION events_default_available_seats() RETURNS TRIGGER AS $$
BEGIN
    IF NEW.available_seats IS NULL THEN
        NEW.available_seats := NEW.total_seats;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER events_default_available_seats
    BEFORE INSERT ON events
    FOR EACH ROW EXECUTE FUNCTION events_default_available_seats();

-- ---------------------------------------------------------------------------
-- Trigger: an event's organizer must be a user with the organizer role.
-- ---------------------------------------------------------------------------
CREATE FUNCTION events_check_organizer() RETURNS TRIGGER AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM users WHERE id = NEW.organizer_id AND role = 'organizer') THEN
        RAISE EXCEPTION 'User % is not an organizer', NEW.organizer_id;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER events_check_organizer
    BEFORE INSERT OR UPDATE OF organizer_id ON events
    FOR EACH ROW EXECUTE FUNCTION events_check_organizer();

-- ---------------------------------------------------------------------------
-- Trigger: an organizer cannot book tickets for their own event.
-- ---------------------------------------------------------------------------
CREATE FUNCTION bookings_check_not_own_event() RETURNS TRIGGER AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM events WHERE id = NEW.event_id AND organizer_id = NEW.attendee_id) THEN
        RAISE EXCEPTION 'An organizer cannot book their own event %', NEW.event_id;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER bookings_check_not_own_event
    BEFORE INSERT OR UPDATE OF event_id, attendee_id ON bookings
    FOR EACH ROW EXECUTE FUNCTION bookings_check_not_own_event();

-- ---------------------------------------------------------------------------
-- Trigger: status can only move from confirmed to cancelled.
-- Cancelling restores the booking's seats; the row stays in the history.
-- ---------------------------------------------------------------------------
CREATE FUNCTION bookings_cancel() RETURNS TRIGGER AS $$
BEGIN
    IF OLD.status = 'cancelled' AND NEW.status = 'confirmed' THEN
        RAISE EXCEPTION 'A cancelled booking cannot be confirmed again';
    END IF;

    IF OLD.status = 'confirmed' AND NEW.status = 'cancelled' THEN
        UPDATE events
        SET available_seats = available_seats + OLD.tickets_booked
        WHERE id = OLD.event_id;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER bookings_cancel
    BEFORE UPDATE OF status ON bookings
    FOR EACH ROW EXECUTE FUNCTION bookings_cancel();

-- ---------------------------------------------------------------------------
-- Making a booking (run as one transaction by the application):
--
--   BEGIN;
--   -- lock the event row and take the seats only if enough are left
--   UPDATE events
--   SET available_seats = available_seats - :tickets
--   WHERE id = :event_id AND available_seats >= :tickets
--   RETURNING price;                       -- 0 rows returned => reject, ROLLBACK
--
--   INSERT INTO bookings (event_id, attendee_id, tickets_booked, total_price)
--   VALUES (:event_id, :user_id, :tickets, :tickets * :price);
--   COMMIT;
--
-- The seat count is not changed by a trigger on INSERT so that historical rows
-- (such as the sample data, whose seat counts already include the bookings)
-- can be loaded as they are.
-- ---------------------------------------------------------------------------
