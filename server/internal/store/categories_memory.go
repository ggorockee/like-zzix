package store

import (
	"context"
	"sort"
)

func (m *Memory) cats() map[string]Category {
	if m.categories == nil {
		m.categories = map[string]Category{}
		for _, c := range BuiltinCategories {
			c.UpdatedAt, c.UpdatedBy = m.now(), "migration"
			m.categories[c.ID] = c
		}
	}
	return m.categories
}

func (m *Memory) ListCategories(context.Context) ([]Category, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make([]Category, 0, len(m.cats()))
	for _, c := range m.cats() {
		out = append(out, c)
	}
	sort.Slice(out, func(a, b int) bool {
		if out[a].SortOrder != out[b].SortOrder {
			return out[a].SortOrder < out[b].SortOrder
		}
		return out[a].ID < out[b].ID
	})
	return out, nil
}

func (m *Memory) CreateCategory(_ context.Context, c Category, by string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if _, ok := m.cats()[c.ID]; ok {
		return ErrExists
	}
	c.UpdatedAt, c.UpdatedBy = m.now(), by
	m.cats()[c.ID] = c
	return nil
}

func (m *Memory) UpdateCategory(_ context.Context, c Category, by string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if _, ok := m.cats()[c.ID]; !ok {
		return ErrNotFound
	}
	c.UpdatedAt, c.UpdatedBy = m.now(), by
	m.cats()[c.ID] = c
	return nil
}

func (m *Memory) DeleteCategory(_ context.Context, id string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if _, ok := m.cats()[id]; !ok {
		return ErrNotFound
	}
	delete(m.cats(), id)
	return nil
}
