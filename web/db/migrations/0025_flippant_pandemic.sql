CREATE TABLE `gamma_snapshots` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`ticker` text NOT NULL,
	`scope` text NOT NULL,
	`date` text NOT NULL,
	`bucket` integer NOT NULL,
	`spot` real NOT NULL,
	`call_gex` real NOT NULL,
	`put_gex` real NOT NULL,
	`net_gex` real NOT NULL,
	`call_wall` real,
	`put_wall` real,
	`flip` real,
	`expiries` text NOT NULL,
	`ladder` text NOT NULL,
	`captured_at` integer NOT NULL
);
--> statement-breakpoint
CREATE UNIQUE INDEX `gamma_snap_key_idx` ON `gamma_snapshots` (`ticker`,`scope`,`bucket`);--> statement-breakpoint
CREATE INDEX `gamma_snap_day_idx` ON `gamma_snapshots` (`ticker`,`scope`,`date`);