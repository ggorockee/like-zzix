package presets

import (
	"encoding/json"
	"errors"
	"fmt"
	"math"
)

// Composition is the judging data the app draws and checks (the same shape as
// an item of compositions.json without its text fields). Coordinates are
// fractions of a 3:4 portrait viewfinder.
type Composition struct {
	Elements   []Element      `json:"elements"`
	Subjects   []Subject      `json:"subjects"`
	Silhouette [][][2]float64 `json:"silhouette,omitempty"`
	Scene      string         `json:"scene,omitempty"`
	SizeFixed  bool           `json:"size_fixed,omitempty"`
	Angle      *Angle         `json:"angle,omitempty"`
}

// Element is a guide drawn on the viewfinder.
type Element struct {
	Type   string       `json:"type"`
	Points [][2]float64 `json:"points,omitempty"`
	Rect   []float64    `json:"rect,omitempty"`
	Radius float64      `json:"radius,omitempty"`
	Cols   int          `json:"cols,omitempty"`
	Rows   int          `json:"rows,omitempty"`
	Label  string       `json:"label,omitempty"`
	Style  string       `json:"style,omitempty"`
	Role   string       `json:"role,omitempty"`
	Closed bool         `json:"closed,omitempty"`
	Curve  bool         `json:"curve,omitempty"`
	Weight float64      `json:"weight,omitempty"`
}

// Subject is where a person should be.
type Subject struct {
	Detect string     `json:"detect"`
	Anchor [2]float64 `json:"anchor,omitempty"`
	Radius float64    `json:"radius,omitempty"`
	Size   [2]float64 `json:"size,omitempty"`
	Head   [2]float64 `json:"head,omitempty"`
	Bottom [2]float64 `json:"bottom,omitempty"`
	Span   string     `json:"span,omitempty"`
	Gaze   string     `json:"gaze,omitempty"`
	Label  string     `json:"label,omitempty"`
}

// Angle is the recommended camera elevation (degrees).
type Angle struct {
	ElevationMin  float64 `json:"elevation_min"`
	ElevationMax  float64 `json:"elevation_max"`
	RollTolerance float64 `json:"roll_tolerance,omitempty"`
}

var (
	elementTypes = map[string]bool{"line": true, "rect": true, "arrow": true, "grid": true, "circle": true}
	spans        = map[string]bool{"head": true, "shoulders": true, "hips": true, "feet": true}
	scenes       = map[string]bool{"": true, "plain": true, "floor": true, "corridor": true, "door": true, "wall": true, "hill": true, "table": true}
)

// a point may sit slightly outside the frame (guides that run off the edge)
func inFrame(p [2]float64) bool {
	return !math.IsNaN(p[0]) && !math.IsNaN(p[1]) && p[0] >= -0.5 && p[0] <= 1.5 && p[1] >= -0.5 && p[1] <= 1.5
}

// ValidateComposition checks what the app needs to judge with it.
func ValidateComposition(raw json.RawMessage) error {
	var c Composition
	if err := json.Unmarshal(raw, &c); err != nil {
		return err
	}
	if len(c.Subjects) == 0 || len(c.Subjects) > 4 {
		return errors.New("subjects must have 1 to 4 people")
	}
	if len(c.Elements) > 40 {
		return errors.New("too many elements (max 40)")
	}
	for i, s := range c.Subjects {
		switch s.Detect {
		case "face":
			// size = 얼굴 상자 높이 [최소, 최대] (뷰파인더 높이 대비), radius = 얼굴 중심 허용 반경
			if !inFrame(s.Anchor) || s.Radius <= 0 || s.Radius > 0.5 || s.Size[0] <= 0 || s.Size[1] <= s.Size[0] || s.Size[1] > 1.5 {
				return fmt.Errorf("subject %d: face needs anchor, radius (0~0.5] and size [min, max] with 0 < min < max", i)
			}
			if s.Gaze != "" && s.Gaze != "left" && s.Gaze != "right" {
				return fmt.Errorf("subject %d: gaze must be left or right", i)
			}
		case "body":
			if !inFrame(s.Head) || !inFrame(s.Bottom) || s.Bottom[1] <= s.Head[1] || !spans[s.Span] {
				return fmt.Errorf("subject %d: body needs head above bottom and span head|shoulders|hips|feet", i)
			}
		default:
			return fmt.Errorf("subject %d: detect must be face or body", i)
		}
	}
	for i, e := range c.Elements {
		if !elementTypes[e.Type] {
			return fmt.Errorf("element %d: unknown type %q", i, e.Type)
		}
		for _, p := range e.Points {
			if !inFrame(p) {
				return fmt.Errorf("element %d: point out of range", i)
			}
		}
		switch e.Type {
		case "line", "arrow":
			if len(e.Points) < 2 {
				return fmt.Errorf("element %d: %s needs 2+ points", i, e.Type)
			}
		case "rect":
			if len(e.Rect) != 4 || e.Rect[2] <= 0 || e.Rect[3] <= 0 {
				return fmt.Errorf("element %d: rect needs [x, y, w, h]", i)
			}
		case "circle":
			if len(e.Points) != 1 || e.Radius <= 0 {
				return fmt.Errorf("element %d: circle needs 1 center point and radius", i)
			}
		case "grid":
			if e.Cols < 0 || e.Cols > 6 || e.Rows < 0 || e.Rows > 6 {
				return fmt.Errorf("element %d: grid cols/rows 0~6", i)
			}
		}
	}
	for i, poly := range c.Silhouette {
		if len(poly) > 400 {
			return fmt.Errorf("silhouette %d: too many points", i)
		}
		for _, p := range poly {
			if !inFrame(p) {
				return fmt.Errorf("silhouette %d: point out of range", i)
			}
		}
	}
	if !scenes[c.Scene] {
		return fmt.Errorf("unknown scene %q", c.Scene)
	}
	if c.Angle != nil && c.Angle.ElevationMin > c.Angle.ElevationMax {
		return errors.New("angle: elevation_min > elevation_max")
	}
	return nil
}
