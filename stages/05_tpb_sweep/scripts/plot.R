library(ggplot2)
library(dplyr)
library(purrr)
library(readr)
library(tidyr)
library(forcats)
library(scales)

data_dir  <- file.path("data")
plots_dir <- file.path("plots")
dir.create(plots_dir, showWarnings = FALSE)

csv_files <- list.files(data_dir, pattern = "results_all\\.csv$", recursive = TRUE, full.names = TRUE)
if (length(csv_files) == 0) stop("Nenhum results_all.csv encontrado em data/")

df <- map_dfr(csv_files, read_csv, col_types = cols()) %>%
  filter(!is.na(time_seconds)) %>%
  mutate(tpb = factor(threads_per_block, levels = sort(unique(threads_per_block))))

theme_set(theme_minimal(base_size = 13))
pal <- "viridis"

dim_fixo <- unique(df$dim)
subt <- sprintf("dim=%s — comparando threads_per_block ∈ {%s}",
                paste(dim_fixo, collapse = "/"),
                paste(levels(df$tpb), collapse = ", "))

chk <- df %>%
  group_by(num_particles) %>%
  summarise(n_frozen = n_distinct(frozen_particles),
            n_total  = n_distinct(total_points), .groups = "drop") %>%
  filter(n_frozen > 1 | n_total > 1)
if (nrow(chk) > 0) {
  warning("ATENÇÃO: frozen/total divergem entre tpb em algum nível!")
  print(chk)
} else {
  message("OK: frozen_particles/total_points idênticos entre todos os tpb.")
}

mean_df <- df %>%
  group_by(tpb, num_particles) %>%
  summarise(mean_time = mean(time_seconds), sd_time = sd(time_seconds), .groups = "drop")

pd <- position_dodge(4000)
p1 <- mean_df %>%
  ggplot(aes(x = num_particles, y = mean_time, color = tpb, group = tpb)) +
  geom_errorbar(aes(ymin = mean_time - sd_time, ymax = mean_time + sd_time),
                width = 2000, linewidth = 0.4, alpha = 0.6, position = pd) +
  geom_line(linewidth = 1, position = pd) + geom_point(size = 2, position = pd) +
  scale_x_continuous(labels = scales::label_number(scale = 1e-3, suffix = "k")) +
  scale_color_viridis_d(name = "tpb", option = pal, end = 0.9) +
  labs(title = "Tempo de execução × Número de partículas (por tpb)",
       subtitle = paste0(subt, " — barras = média ± DP"), x = "Número de partículas", y = "Tempo médio (s)")
ggsave(file.path(plots_dir, "time_vs_particles_by_tpb.png"), p1, width = 8, height = 5, dpi = 150)

p2 <- mean_df %>%
  mutate(us_per_particle = mean_time / num_particles * 1e6) %>%
  ggplot(aes(x = num_particles, y = us_per_particle, color = tpb)) +
  geom_line(linewidth = 1) + geom_point(size = 2) +
  scale_x_continuous(labels = scales::label_number(scale = 1e-3, suffix = "k")) +
  scale_color_viridis_d(name = "tpb", option = pal, end = 0.9) +
  labs(title = "Custo por partícula × Número de partículas (por tpb)",
       subtitle = subt, x = "Número de partículas", y = "Tempo por partícula (µs)")
ggsave(file.path(plots_dir, "us_per_particle_by_tpb.png"), p2, width = 8, height = 5, dpi = 150)

energy_files <- list.files(data_dir, pattern = "energy_summary_tpb.*\\.csv$",
                           recursive = TRUE, full.names = TRUE)
if (length(energy_files) > 0) {
  edf_raw <- map_dfr(energy_files, read_csv, col_types = cols()) %>%
    mutate(tpb = factor(tpb, levels = sort(unique(tpb))),
           j_per_particle_mj = energy_j / num_particles * 1e3)

  edf <- edf_raw %>%
    group_by(tpb) %>%
    summarise(num_particles = first(num_particles),
              reps = n(),
              prog_time_s = mean(prog_time_s),
              energy_j = mean(energy_j),
              net_energy_j = mean(net_energy_j),
              power_mean_w = mean(power_mean_w),
              j_per_particle_mj = mean(j_per_particle_mj),
              .groups = "drop")

  np_fix <- unique(edf$num_particles)
  dec <- edf %>%
    select(tpb, prog_time_s, j_per_particle_mj) %>%
    pivot_longer(c(prog_time_s, j_per_particle_mj),
                 names_to = "metric", values_to = "value") %>%
    mutate(metric = recode(metric,
                           prog_time_s = "Tempo (s)",
                           j_per_particle_mj = "Energia (mJ/partícula)"))
  p3 <- dec %>%
    ggplot(aes(x = tpb, y = value, fill = tpb)) +
    geom_col(alpha = 0.85) +
    geom_text(aes(label = sprintf("%.3g", value)), vjust = -0.3, size = 3.2) +
    facet_wrap(~ metric, scales = "free_y") +
    scale_fill_viridis_d(option = pal, end = 0.9, guide = "none") +
    labs(title = sprintf("Decisão: tempo e energia × tpb (num_particles=%s)",
                         paste(np_fix, collapse = "/")),
         subtitle = sprintf("Menor é melhor — média de %d reps, metodologia clean (parte do idle)",
                            unique(edf$reps)),
         x = "threads_per_block", y = NULL)
  ggsave(file.path(plots_dir, "decision_time_energy_by_tpb.png"), p3, width = 9, height = 4.5, dpi = 150)

  write_csv(edf_raw, file.path(plots_dir, "energy_by_tpb.csv"))
  message("Energia por tpb (média de ", unique(edf$reps), " reps, metodologia clean):")
  print(edf %>% select(tpb, reps, prog_time_s, energy_j, net_energy_j, power_mean_w, j_per_particle_mj), n = Inf)
} else {
  message("Nenhum energy_summary_tpb*.csv encontrado — pulando plots de energia.")
}

sample_files <- list.files(data_dir, pattern = "energy_samples_tpb.*\\.csv$",
                           recursive = TRUE, full.names = TRUE)
if (length(sample_files) > 0) {
  edf_time <- map_dfr(sample_files, function(f) {
    tpb_val <- as.integer(sub(".*tpb([0-9]+).*", "\\1", basename(f)))
    read_csv(f, col_types = cols()) %>%
      mutate(tpb = factor(tpb_val, levels = sort(unique(tpb_val))))
  }) %>%
    filter(rep == 1) %>%
    group_by(tpb) %>%
    mutate(t_rel = epoch_s - min(epoch_s)) %>%
    ungroup()
  p4 <- edf_time %>%
    ggplot(aes(x = t_rel, y = power_w, color = tpb, group = tpb)) +
    geom_line(linewidth = 0.8) + geom_point(size = 1.5) +
    scale_x_continuous(limits = c(0, NA)) +
    scale_color_viridis_d(name = "tpb", option = pal, end = 0.9) +
    labs(title = "Potência × Tempo de execução (por tpb)",
         subtitle = "rep 1 — metodologia clean (parte do idle)",
         x = "Tempo (s)", y = "Potência (W)")
  ggsave(file.path(plots_dir, "power_vs_time_by_tpb.png"), p4, width = 8, height = 5, dpi = 150)
} else {
  message("Nenhum energy_samples_tpb*.csv encontrado — pulando plot de potência.")
}

summary_stats <- df %>%
  group_by(tpb, num_particles, dim) %>%
  summarise(mean_time = mean(time_seconds), sd_time = sd(time_seconds),
            min_time = min(time_seconds), max_time = max(time_seconds),
            .groups = "drop") %>%
  arrange(tpb, num_particles)
print(summary_stats, n = Inf)
write_csv(summary_stats, file.path(plots_dir, "summary_stats.csv"))
message("Plots salvos em ", plots_dir)
