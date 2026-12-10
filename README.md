# Zero-downtime primary key migration: bigint → UUID

Design doc and runnable demo for changing a 500M-row PostgreSQL table's primary key from a sequential
integer to a UUID, with zero dropped writes and no full-table lock.

Work in progress.
