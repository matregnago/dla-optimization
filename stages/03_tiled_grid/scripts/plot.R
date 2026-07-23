library(ggplot2)
library(dplyr)
library(purrr)
library(readr)
library(tidyr)
library(scales)

data_dir  <- file.path("data")
plots_dir <- file.path("plots")
dir.create(plots_dir, showWarnings = FALSE)

csv_files <- list.files(data_dir, pattern = "results\\.csv$", recursive = TRUE, full.names = TRUE)
if (length(csv_files) == 0) stop("Nenhum results.csv encontrado em data/")

df <- map_dfr(csv_files, read_csv, col_types = cols()) %>%
  filter(!is.na(time_seconds))

theme_set(theme_minimal(base_size = 13))

dim_fixo <- unique(df$dim)
tpb_fixo <- unique(df$threads_per_block)
subt <- sprintf("dim=%s, threads_per_block=%s, %d reps/nível",
                paste(dim_fixo, collapse = "/"),
                paste(tpb_fixo, collapse = "/"),
                max(table(df$num_particles)))

agg_err <- df %>%
  group_by(num_particles) %>%
  summarise(
    mean_time = mean(time_seconds),
    sd_time   = sd(time_seconds),
    se_time   = sd_time / sqrt(n()),
    .groups   = "drop"
  )

p1 <- agg_err %>%
  ggplot(aes(x = num_particles, y = mean_time)) +
  geom_errorbar(aes(ymin = mean_time - sd_time,
                    ymax = mean_time + sd_time),
                width = 2000, color = "grey50", linewidth = 0.5) +
  geom_line(color = "steelblue", linewidth = 0.8) +
  geom_point(color = "steelblue", size = 2) +
  scale_x_continuous(labels = scales::label_number(scale = 1e-3, suffix = "k")) +
  scale_y_continuous(limits = c(0, NA)) +
  labs(
    title = "Tempo de execução × Número de partículas",
    subtitle = paste0(subt, " — barras = média ± DP"),
    x = "Número de partículas", y = "Tempo (s)"
  )
ggsave(file.path(plots_dir, "time_vs_particles.png"), p1, width = 8, height = 5, dpi = 150)

thr <- df %>%
  group_by(num_particles) %>%
  summarise(mean_time = mean(time_seconds), .groups = "drop") %>%
  mutate(throughput = num_particles / mean_time)

p2 <- thr %>%
  ggplot(aes(x = num_particles, y = throughput)) +
  geom_line(color = "coral", linewidth = 1) +
  geom_point(color = "coral", size = 2) +
  scale_x_continuous(labels = scales::label_number(scale = 1e-3, suffix = "k")) +
  labs(
    title = "Vazão × Número de partículas",
    subtitle = paste(subt, "— platô = GPU saturada"),
    x = "Número de partículas", y = "Partículas congeladas / segundo"
  )
ggsave(file.path(plots_dir, "throughput_vs_particles.png"), p2, width = 8, height = 5, dpi = 150)

p3 <- df %>%
  group_by(num_particles) %>%
  summarise(mean_time = mean(time_seconds), .groups = "drop") %>%
  mutate(us_per_particle = mean_time / num_particles * 1e6) %>%
  ggplot(aes(x = num_particles, y = us_per_particle)) +
  geom_line(color = "seagreen", linewidth = 1) +
  geom_point(color = "seagreen", size = 2) +
  scale_x_continuous(labels = scales::label_number(scale = 1e-3, suffix = "k")) +
  labs(
    title = "Custo por partícula × Número de partículas",
    subtitle = subt,
    x = "Número de partículas", y = "Tempo médio por partícula (µs)"
  )
ggsave(file.path(plots_dir, "us_per_particle.png"), p3, width = 8, height = 5, dpi = 150)

energy_summary_files <- list.files(data_dir, pattern = "energy_summary\\.csv$",
                                    recursive = TRUE, full.names = TRUE)
energy_sample_files <- list.files(data_dir, pattern = "energy_samples\\.csv$",
                                   recursive = TRUE, full.names = TRUE)

if (length(energy_summary_files) > 0) {
  esum <- map_dfr(energy_summary_files, read_csv, col_types = cols())
  message("Energia (clean, cooldown, ", nrow(esum), " reps):")
  print(esum, n = Inf)
  write_csv(esum, file.path(plots_dir, "energy_summary_clean.csv"))

  long <- esum %>%
    summarise(energy_mean = mean(energy_j), energy_sd = sd(energy_j),
              net_mean = mean(net_energy_j), net_sd = sd(net_energy_j),
              reps = n()) %>%
    transmute(`Energia total (J)` = energy_mean, e_sd = energy_sd,
              `Energia acima do idle (J)` = net_mean, n_sd = net_sd, reps) %>%
    pivot_longer(c(`Energia total (J)`, `Energia acima do idle (J)`),
                 names_to = "tipo", values_to = "energia") %>%
    mutate(sd = if_else(tipo == "Energia total (J)", e_sd, n_sd))

  p_energy <- ggplot(long, aes(tipo, energia, fill = tipo)) +
    geom_col(width = 0.6, show.legend = FALSE) +
    geom_errorbar(aes(ymin = energia - sd, ymax = energia + sd), width = 0.2) +
    geom_text(aes(label = sprintf("%.1f", energia)), vjust = -0.6, size = 3.2) +
    labs(title = "Energia (metodologia clean, parte do idle)",
         subtitle = sprintf("num_particles=70000 — média ± desvio de %d reps", unique(long$reps)),
         x = NULL, y = "Energia (J)")
  ggsave(file.path(plots_dir, "energy_clean.png"), p_energy, width = 6, height = 5, dpi = 150)
} else {
  message("Nenhum energy_summary.csv encontrado — pulando plot de energia.")
}

if (length(energy_sample_files) > 0) {
  edf <- map_dfr(energy_sample_files, read_csv, col_types = cols()) %>%
    filter(rep == 1) %>%
    arrange(epoch_s) %>%
    mutate(t_rel = epoch_s - min(epoch_s))
  p4 <- edf %>%
    ggplot(aes(x = t_rel, y = power_w)) +
    geom_line(color = "purple", linewidth = 0.8) +
    geom_point(color = "purple", size = 1.5) +
    scale_x_continuous(limits = c(0, NA)) +
    labs(title = "Potência × Tempo de execução",
         subtitle = "rep 1 — metodologia clean (parte do idle)",
         x = "Tempo (s)", y = "Potência (W)")
  ggsave(file.path(plots_dir, "power_vs_time.png"), p4, width = 8, height = 5, dpi = 150)
} else {
  message("Nenhum energy_samples.csv encontrado — pulando plot de potência.")
}

summary_stats <- df %>%
  group_by(num_particles, dim, threads_per_block) %>%
  summarise(
    mean_time = mean(time_seconds),
    sd_time   = sd(time_seconds),
    min_time  = min(time_seconds),
    max_time  = max(time_seconds),
    .groups   = "drop"
  ) %>%
  arrange(dim, num_particles, threads_per_block)

print(summary_stats, n = Inf)
write_csv(summary_stats, file.path(plots_dir, "summary_stats.csv"))
message("Plots salvos em ", plots_dir)
