package store

import (
	"context"

	"github.com/jackc/pgx/v5"
)

func (p *Postgres) ListCategories(ctx context.Context) ([]Category, error) {
	rows, err := p.pool.Query(ctx,
		`SELECT id, name, sort_order, visible, updated_at, updated_by FROM categories ORDER BY sort_order, id`)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (Category, error) {
		var c Category
		return c, r.Scan(&c.ID, &c.Name, &c.SortOrder, &c.Visible, &c.UpdatedAt, &c.UpdatedBy)
	})
}

func (p *Postgres) CreateCategory(ctx context.Context, c Category, by string) error {
	_, err := p.pool.Exec(ctx,
		`INSERT INTO categories (id, name, sort_order, visible, updated_by) VALUES ($1, $2, $3, $4, $5)`,
		c.ID, c.Name, c.SortOrder, c.Visible, by)
	if isUnique(err) {
		return ErrExists
	}
	return err
}

func (p *Postgres) UpdateCategory(ctx context.Context, c Category, by string) error {
	return expectOne(p.pool.Exec(ctx,
		`UPDATE categories SET name = $2, sort_order = $3, visible = $4, updated_by = $5, updated_at = now() WHERE id = $1`,
		c.ID, c.Name, c.SortOrder, c.Visible, by))
}

func (p *Postgres) DeleteCategory(ctx context.Context, id string) error {
	return expectOne(p.pool.Exec(ctx, `DELETE FROM categories WHERE id = $1`, id))
}
