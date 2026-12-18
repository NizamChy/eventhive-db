# EventHive Event Booking System

## Project Overview
EventHive is a PostgreSQL database for an event booking platform.
Organizers publish events with a fixed number of seats and a ticket price, and users book one or more tickets per booking.
The database answers the questions an organizer cares about: the full booking history, which events have never been booked, which upcoming tech events still have seats, and how many tickets and how much revenue each popular event has earned.

The project shows relational design (primary keys, foreign keys, constraints) together with four core SQL query types: joins, existence checks, filtering and grouped reports.

---

## Design Considerations
- The database has three tables: `users`, `events` and `bookings`.
- `users` holds both attendees and organizers. The `role` column tells them apart, so one person needs only one account. Both roles can book tickets.
- Attendance is a many-to-many relationship (a user attends many events, an event has many attendees). It is resolved through `bookings`, which also stores the extra data of each booking: ticket count, price and status.
- The organizer relationship (`events.organizer_id`) is separate from attendance (`bookings.attendee_id`), even though both point to `users`.
- A user can book the same event more than once, so there is no unique rule on `(event_id, attendee_id)`.
- Roles and booking statuses use CHECK constraints instead of ENUM types, so the allowed values are easy to change later.
- Money is stored as `NUMERIC(10,2)`: exact, with two decimal places, and never negative.
- A booking stores its `total_price` at the time of booking (tickets × price on that day). A later price change on the event does not touch old bookings. In the sample data, event 104 went from 300 to 350, and booking 4 still shows 300.00.
- `available_seats` always stays between 0 and `total_seats`. A new event starts with all seats available.
- Cancelling a booking does not delete it. The status changes to `cancelled`, the seats go back to the event, and the row stays in the history. Reports on sales and revenue only count `confirmed` bookings.
- Event dates use `TIMESTAMPTZ`, so a time such as `2027-02-01 09:00:00+06` (Dhaka) is compared correctly whatever the server's time zone is.
- Passwords are stored as hashes, never as plain text.
- Every table has `created_at` and `updated_at` timestamps that fill in automatically. A trigger refreshes `updated_at` on every update.
- The full table definitions are in [`schema.sql`](schema.sql).

---

## Database Tables

### Users Table
Stores everyone who uses EventHive: attendees and organizers.

Attributes:
- id (Primary Key, auto-generated integer)
- name (VARCHAR, required)
- email (VARCHAR, Unique, required)
- password (VARCHAR, required, hashed)
- role (`attendee` or `organizer`, default `attendee`)
- created_at, updated_at (TIMESTAMPTZ, default now)

---

### Events Table
Stores the events that organizers publish.

Attributes:
- id (Primary Key, auto-generated integer)
- title (VARCHAR, required, not unique because different events can share a title)
- description (TEXT, required)
- category (VARCHAR, required, for example `tech`, `music`, `workshop`)
- date (TIMESTAMPTZ, required, start date and time)
- location (VARCHAR, required)
- total_seats (INTEGER, required, greater than 0)
- available_seats (INTEGER, required, between 0 and total_seats, starts equal to total_seats)
- price (NUMERIC(10,2), required, 0 or more, price per ticket)
- organizer_id (Foreign Key referencing Users, required, must be a user with the organizer role)
- created_at, updated_at (TIMESTAMPTZ, default now)

---

### Bookings Table
Stores every booking. It links users and events.

Attributes:
- id (Primary Key, auto-generated integer)
- event_id (Foreign Key referencing Events, required)
- attendee_id (Foreign Key referencing Users, required; an organizer cannot book their own event)
- tickets_booked (INTEGER, required, at least 1)
- total_price (NUMERIC(10,2), required, 0 or more, fixed at booking time)
- status (`confirmed` or `cancelled`, default `confirmed`; can only change from confirmed to cancelled)
- created_at, updated_at (TIMESTAMPTZ, default now)

---

## Table Relationships

| Relationship | Forward | Reverse | Meaning |
|---|:---:|:---:|---|
| User organizes Events | 1:N | N:1 | An organizer can run zero or more events. Each event has exactly one organizer (`events.organizer_id`). |
| User makes Bookings | 1:N | N:1 | A user can make zero or more bookings. Each booking belongs to one user (`bookings.attendee_id`). |
| Event receives Bookings | 1:N | N:1 | An event can have zero or more bookings. Each booking is for one event (`bookings.event_id`). |
| Users ↔ Events (attendance) | M:N | M:N | A user can attend many events and an event can have many attendees. The `bookings` table sits in the middle and holds the ticket count, price and status. |

---

## ERD
[EventHive ERD on drawSQL](https://drawsql.app/teams/nizam-chowdhury/diagrams/eventhive)

The drawSQL diagram shows every table, column, data type, PK, FK and default, with crow's-foot connectors (one end = 1, many end = N). drawSQL displays the `role` and `status` value lists as "enum"; in the actual schema they are `VARCHAR` columns with CHECK constraints. Two notes on the canvas list the CHECK and business-rule constraints and label both ends of each relationship (1:N forward, N:1 reverse). The same diagram in Mermaid:

```mermaid
erDiagram
    USERS ||--o{ EVENTS : "organizes (1:N)"
    USERS ||--o{ BOOKINGS : "makes (1:N)"
    EVENTS ||--o{ BOOKINGS : "receives (1:N)"

    USERS {
        integer id PK "auto-generated"
        varchar name "required"
        varchar email UK "required"
        varchar password "required, hashed"
        varchar role "attendee | organizer, default attendee"
        timestamptz created_at "default now()"
        timestamptz updated_at "default now()"
    }

    EVENTS {
        integer id PK "auto-generated"
        varchar title "required, not unique"
        text description "required"
        varchar category "required"
        timestamptz date "required"
        varchar location "required"
        integer total_seats "required, > 0"
        integer available_seats "required, 0..total_seats"
        numeric price "NUMERIC(10,2), >= 0"
        integer organizer_id FK "required, references users.id"
        timestamptz created_at "default now()"
        timestamptz updated_at "default now()"
    }

    BOOKINGS {
        integer id PK "auto-generated"
        integer event_id FK "required, references events.id"
        integer attendee_id FK "required, references users.id"
        integer tickets_booked "required, >= 1"
        numeric total_price "NUMERIC(10,2), >= 0, snapshot"
        varchar status "confirmed | cancelled, default confirmed"
        timestamptz created_at "default now()"
        timestamptz updated_at "default now()"
    }
```

---

## queries.sql Explanation

All four queries are in the [`queries.sql`](queries.sql) file, in order, and each one is labelled with a comment (`-- Query 1` to `-- Query 4`).

---

### Query 1: INNER JOIN
Requirement:
Show every booking with the attendee's name and the event's title, ordered by booking ID.

Explanation:
`bookings` is joined to `users` through `attendee_id` and to `events` through `event_id`, both with INNER JOIN.
Because of the foreign keys, every booking has a valid user and a valid event, so no booking is lost by the inner joins.
There is no status filter, so cancelled bookings are listed too, and `total_price` shows the original amount stored at booking time.
`ORDER BY b.id ASC` gives the lowest booking ID first.

---

### Query 2: NOT EXISTS
Requirement:
Find events that have never received a booking.

Explanation:
For each event, the inner SELECT looks for any row in `bookings` with that `event_id`.
NOT EXISTS keeps the event only when that search finds nothing.
The inner query does not check the status, so an event whose only booking was cancelled (event 106) still has booking history and is not listed. Only events 103 and 105 are returned.

---

### Query 3: WHERE, AND, ORDER BY
Requirement:
List tech events that have at least one available seat and start on or after 1 February 2027, 09:00 Dhaka time.

Explanation:
Three conditions are joined with AND: the category is `tech`, `available_seats > 0`, and `date >= '2027-02-01 09:00:00+06'`.
The cutoff is a fixed `TIMESTAMPTZ` with the +06 offset, so it does not depend on today's date or the server's time zone, and `>=` includes an event that starts exactly at the cutoff (event 103).
Event 104 starts later but has no seats left, and event 106 starts before the cutoff, so both are filtered out.
The result is sorted by start time, then by event ID.

---

### Query 4: WHERE, GROUP BY, HAVING, COUNT, SUM
Requirement:
For events with more than two confirmed bookings, show the number of confirmed bookings, tickets sold and revenue.

Explanation:
`events` is joined to `bookings`, and WHERE removes cancelled bookings before the grouping happens, because WHERE filters rows.
GROUP BY event ID makes one group per event, which keeps two events with the same title (101 and 104, both "SQL Bootcamp") separate.
`COUNT(b.id)` counts the confirmed bookings, `SUM(b.tickets_booked)` adds up tickets sold, and `SUM(b.total_price)` adds up revenue from the stored booking totals, so old prices are respected.
HAVING then removes groups with two or fewer confirmed bookings, because HAVING filters groups after COUNT and SUM are calculated. Event 102 sold five tickets but in only two confirmed bookings, so it is left out.
The result is sorted by revenue (highest first), then by event ID, so event 101 comes before event 107 when both earn 3000.00.

---

## Key Features
- Three-table design with primary keys, foreign keys, unique, required, default and range (CHECK) constraints
- Ticket price snapshot stored at booking time
- Cancelled bookings kept in history but excluded from sales and revenue
- Triggers for `updated_at`, initial available seats, organizer role, "no booking your own event" and seat restore on cancel
- Use of INNER JOIN, NOT EXISTS, WHERE, GROUP BY, HAVING, COUNT and SUM
- Queries tested in PostgreSQL against the sample dataset (5 users, 7 events, 15 bookings); all four outputs match the expected results

---

## Viva Video
VIVA_VIDEO_LINK_HERE

---

## Conclusion
EventHive shows how an event booking platform can be modelled with three related tables, where `bookings` resolves the many-to-many link between users and events and keeps a reliable history. With the right keys and constraints in place, the reports (booking history, never-booked events, available events and sales revenue) become short, readable SQL queries.

---

## How to run
Run `schema.sql` first to create the tables and sample data, then run `queries.sql` to see the four reports.
