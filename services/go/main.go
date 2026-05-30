package main

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"log"
	"math"
	"net/http"
	"os"
	"strconv"
	"time"

	"github.com/gofiber/fiber/v2"
	"github.com/gofiber/fiber/v2/middleware/adaptor"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promauto"
	"github.com/prometheus/client_golang/prometheus/promhttp"
	"github.com/redis/go-redis/v9"
)

var (
	httpRequests = promauto.NewCounterVec(prometheus.CounterOpts{
		Name: "benchmark_http_requests_total",
		Help: "Total HTTP requests",
	}, []string{"endpoint", "method"})
)

type JSONPayload struct {
	ID     int      `json:"id"`
	Name   string   `json:"name"`
	Active bool     `json:"active"`
	Roles  []string `json:"roles"`
}

type WriteRequest struct {
	Operation string `json:"operation"`
	Count     int    `json:"count"`
}

func main() {
	port := env("PORT", "8080")
	dbURL := env("DATABASE_URL", "postgres://benchmark:benchmark@localhost:5432/benchmark?sslmode=disable")
	redisURL := env("REDIS_URL", "redis://localhost:6379")

	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dbURL)
	if err != nil {
		log.Fatalf("database: %v", err)
	}
	defer pool.Close()

	opt, err := redis.ParseURL(redisURL)
	if err != nil {
		log.Fatalf("redis url: %v", err)
	}
	rdb := redis.NewClient(opt)

	app := fiber.New(fiber.Config{DisableStartupMessage: true})
	app.Use(metricsMiddleware)

	app.Get("/health", func(c *fiber.Ctx) error {
		return c.SendString("ok")
	})
	app.Get("/metrics", adaptor.HTTPHandler(promhttp.Handler()))
	app.Get("/plaintext", plaintextHandler)
	app.Get("/json", jsonHandler)
	app.Get("/db-read", dbReadHandler(pool))
	app.Post("/db-write", dbWriteHandler(pool))
	app.Get("/cpu", cpuHandler)
	app.Get("/io", ioHandler(rdb))

	log.Printf("go-fiber listening on :%s", port)
	log.Fatal(app.Listen(":" + port))
}

func metricsMiddleware(c *fiber.Ctx) error {
	err := c.Next()
	httpRequests.WithLabelValues(c.Path(), c.Method()).Inc()
	return err
}

func plaintextHandler(c *fiber.Ctx) error {
	return c.SendString("Hello World")
}

func jsonHandler(c *fiber.Ctx) error {
	payload := JSONPayload{
		ID:     1,
		Name:   "Benchmark",
		Active: true,
		Roles:  []string{"admin", "user"},
	}
	return c.JSON(payload)
}

func dbReadHandler(pool *pgxpool.Pool) fiber.Handler {
	return func(c *fiber.Ctx) error {
		op := c.Query("type", "simple")
		ctx := c.Context()

		switch op {
		case "paginated":
			page, _ := strconv.Atoi(c.Query("page", "1"))
			limit, _ := strconv.Atoi(c.Query("limit", "20"))
			if page < 1 {
				page = 1
			}
			if limit < 1 || limit > 100 {
				limit = 20
			}
			offset := (page - 1) * limit
			rows, err := pool.Query(ctx,
				`SELECT id, name, active FROM benchmark_users ORDER BY id LIMIT $1 OFFSET $2`,
				limit, offset)
			if err != nil {
				return fiber.NewError(fiber.StatusInternalServerError, err.Error())
			}
			defer rows.Close()
			var users []map[string]any
			for rows.Next() {
				var id int
				var name string
				var active bool
				if err := rows.Scan(&id, &name, &active); err != nil {
					return fiber.NewError(fiber.StatusInternalServerError, err.Error())
				}
				users = append(users, map[string]any{"id": id, "name": name, "active": active})
			}
			return c.JSON(users)
		case "join":
			rows, err := pool.Query(ctx, `
				SELECT u.id, u.name, u.active, array_agg(r.role_name) AS roles
				FROM benchmark_users u
				LEFT JOIN benchmark_roles r ON r.user_id = u.id
				GROUP BY u.id, u.name, u.active
				ORDER BY u.id
				LIMIT 50`)
			if err != nil {
				return fiber.NewError(fiber.StatusInternalServerError, err.Error())
			}
			defer rows.Close()
			var result []map[string]any
			for rows.Next() {
				var id int
				var name string
				var active bool
				var roles []string
				if err := rows.Scan(&id, &name, &active, &roles); err != nil {
					return fiber.NewError(fiber.StatusInternalServerError, err.Error())
				}
				result = append(result, map[string]any{"id": id, "name": name, "active": active, "roles": roles})
			}
			return c.JSON(result)
		default:
			var id int
			var name string
			var active bool
			err := pool.QueryRow(ctx,
				`SELECT id, name, active FROM benchmark_users WHERE id = 1`).Scan(&id, &name, &active)
			if err != nil {
				return fiber.NewError(fiber.StatusInternalServerError, err.Error())
			}
			return c.JSON(map[string]any{"id": id, "name": name, "active": active})
		}
	}
}

func dbWriteHandler(pool *pgxpool.Pool) fiber.Handler {
	return func(c *fiber.Ctx) error {
		var req WriteRequest
		if err := c.BodyParser(&req); err != nil {
			req.Operation = "insert"
			req.Count = 1
		}
		if req.Count < 1 {
			req.Count = 1
		}
		if req.Count > 1000 {
			req.Count = 1000
		}
		ctx := c.Context()

		switch req.Operation {
		case "update":
			tag, err := pool.Exec(ctx,
				`UPDATE benchmark_users SET name = $1 WHERE id = 1`,
				fmt.Sprintf("Benchmark-%d", time.Now().UnixNano()))
			if err != nil {
				return fiber.NewError(fiber.StatusInternalServerError, err.Error())
			}
			return c.JSON(map[string]any{"operation": "update", "rows": tag.RowsAffected()})
		case "bulk":
			tx, err := pool.Begin(ctx)
			if err != nil {
				return fiber.NewError(fiber.StatusInternalServerError, err.Error())
			}
			defer tx.Rollback(ctx)
			for i := 0; i < req.Count; i++ {
				_, err := tx.Exec(ctx,
					`INSERT INTO benchmark_items (user_id, title, body) VALUES (1, $1, $2)`,
					fmt.Sprintf("bulk-%d", i), "bulk insert")
				if err != nil {
					return fiber.NewError(fiber.StatusInternalServerError, err.Error())
				}
			}
			if err := tx.Commit(ctx); err != nil {
				return fiber.NewError(fiber.StatusInternalServerError, err.Error())
			}
			return c.JSON(map[string]any{"operation": "bulk", "inserted": req.Count})
		default:
			var id int
			err := pool.QueryRow(ctx,
				`INSERT INTO benchmark_items (user_id, title, body) VALUES (1, $1, $2) RETURNING id`,
				fmt.Sprintf("item-%d", time.Now().UnixNano()), "single insert").Scan(&id)
			if err != nil {
				return fiber.NewError(fiber.StatusInternalServerError, err.Error())
			}
			return c.JSON(map[string]any{"operation": "insert", "id": id})
		}
	}
}

func cpuHandler(c *fiber.Ctx) error {
	op := c.Query("type", "sha256")
	switch op {
	case "gzip":
		data := bytes.Repeat([]byte("benchmark"), 4096)
		var buf bytes.Buffer
		w := gzip.NewWriter(&buf)
		_, _ = w.Write(data)
		_ = w.Close()
		return c.JSON(map[string]any{"compressed_bytes": buf.Len()})
	case "math":
		sum := 0.0
		for i := 1; i <= 100000; i++ {
			sum += math.Sqrt(float64(i)) * math.Sin(float64(i))
		}
		return c.JSON(map[string]any{"result": sum})
	case "fibonacci":
		n, _ := strconv.Atoi(c.Query("n", "35"))
		if n > 45 {
			n = 45
		}
		return c.JSON(map[string]any{"fibonacci": fib(n)})
	case "image":
		img := image.NewRGBA(image.Rect(0, 0, 128, 128))
		for y := 0; y < 128; y++ {
			for x := 0; x < 128; x++ {
				img.Set(x, y, color.RGBA{uint8(x * 2), uint8(y * 2), 128, 255})
			}
		}
		var buf bytes.Buffer
		if err := png.Encode(&buf, img); err != nil {
			return fiber.NewError(fiber.StatusInternalServerError, err.Error())
		}
		return c.JSON(map[string]any{"png_bytes": buf.Len()})
	default:
		data := bytes.Repeat([]byte("benchmark-payload"), 256)
		hash := sha256.Sum256(data)
		return c.JSON(map[string]any{"sha256": hex.EncodeToString(hash[:])})
	}
}

func ioHandler(rdb *redis.Client) fiber.Handler {
	return func(c *fiber.Ctx) error {
		op := c.Query("type", "redis")
		ctx := c.Context()

		switch op {
		case "file":
			content, err := os.ReadFile("/tmp/benchmark-io.txt")
			if err != nil {
				content = []byte("benchmark-file-content")
				_ = os.WriteFile("/tmp/benchmark-io.txt", content, 0644)
			}
			return c.JSON(map[string]any{"bytes": len(content)})
		case "http":
			client := &http.Client{Timeout: 2 * time.Second}
			resp, err := client.Get("http://127.0.0.1:" + env("PORT", "8080") + "/health")
			if err != nil {
				return fiber.NewError(fiber.StatusInternalServerError, err.Error())
			}
			defer resp.Body.Close()
			return c.JSON(map[string]any{"status": resp.StatusCode})
		case "websocket":
			return c.JSON(map[string]any{"websocket": "use GET /io/ws for upgrade"})
		default:
			key := "benchmark:" + strconv.FormatInt(time.Now().UnixNano(), 10)
			if err := rdb.Set(ctx, key, "value", 30*time.Second).Err(); err != nil {
				return fiber.NewError(fiber.StatusInternalServerError, err.Error())
			}
			val, err := rdb.Get(ctx, key).Result()
			if err != nil {
				return fiber.NewError(fiber.StatusInternalServerError, err.Error())
			}
			return c.JSON(map[string]any{"redis_key": key, "value": val})
		}
	}
}

func fib(n int) int {
	if n <= 1 {
		return n
	}
	return fib(n-1) + fib(n-2)
}

func env(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
