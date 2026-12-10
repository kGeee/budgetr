ALTER TABLE `transactions` ADD `import_batch_id` text REFERENCES import_batches(id) ON DELETE set null;--> statement-breakpoint
CREATE INDEX `tx_import_batch_idx` ON `transactions` (`import_batch_id`);
