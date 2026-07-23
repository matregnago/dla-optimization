#!/usr/bin/env Rscript

suppressPackageStartupMessages({
  library(readr); library(dplyr); library(tidyr); library(ggplot2); library(purrr)
})

data_dir  <- file.path("data")
plots_dir <- file.path("plots")
dir.create(plots_dir, showWarnings = FALSE)

samp_files <- list.files(data_dir, pattern = "energy_clean_samples\\.csv$",
                         recursive = TRUE, full.names = TRUE)
if (length(samp_files) == 0) stop("Nenhum energy_clean_samples.csv encontrado em data/")
idle_files <- list.files(data_dir, pattern = "^energy_clean\\.csv$",
                         recursive = TRUE, full.names = TRUE)

samp <- map_dfr(samp_files, read_csv, col_types = cols(
  blk = col_integer(), rep = col_integer(),
  epoch_s = col_double(), power_w = col_double()))

idle <- map_dfr(idle_files, read_csv, col_types = cols()) %>%
  select(blk, rep, idle_w, prog_time_s)

per_run <- samp %>%
  arrange(blk, rep, epoch_s) %>%
  group_by(blk, rep) %>%
  summarise(
    span_s       = max(epoch_s) - min(epoch_s),
    n            = n(),
    power_mean_w = mean(power_w),
    power_max_w  = max(power_w),
    energy_j     = sum(diff(epoch_s) * (head(power_w, -1) + tail(power_w, -1)) / 2),
    .groups = "drop") %>%
  left_join(idle, by = c("blk", "rep")) %>%
  mutate(net_energy_j = energy_j - idle_w * span_s)

per_blk <- per_run %>%
  group_by(blk) %>%
  summarise(
    reps          = n(),
    energy_mean   = mean(energy_j),     energy_sd   = sd(energy_j),
    net_mean      = mean(net_energy_j), net_sd      = sd(net_energy_j),
    power_mean    = mean(power_mean_w), power_max   = mean(power_max_w),
    idle_mean     = mean(idle_w),
    .groups = "drop") %>%
  arrange(blk) %>%
  mutate(blk = factor(blk, levels = sort(unique(blk))))

write_csv(per_run, file.path(plots_dir, "energy_clean_per_run.csv"))
write_csv(per_blk, file.path(plots_dir, "energy_clean_summary.csv"))
message("Resumo por BLK:"); print(per_blk, width = Inf)

pal <- "viridis"

long <- per_blk %>%
  transmute(blk,
            `Energia total (J)`        = energy_mean, e_sd = energy_sd,
            `Energia acima do idle (J)`= net_mean,    n_sd = net_sd) %>%
  pivot_longer(c(`Energia total (J)`, `Energia acima do idle (J)`),
               names_to = "tipo", values_to = "energia") %>%
  mutate(sd = if_else(tipo == "Energia total (J)", e_sd, n_sd))

p1 <- ggplot(long, aes(blk, energia, fill = blk)) +
  geom_col(width = 0.7, show.legend = FALSE) +
  geom_errorbar(aes(ymin = energia - sd, ymax = energia + sd), width = 0.25) +
  geom_text(aes(label = sprintf("%.1f", energia)), vjust = -0.6, size = 3.2) +
  facet_wrap(~tipo, scales = "free_y") +
  scale_fill_viridis_d(option = pal, end = 0.9) +
  labs(title = "Energia por execução limpa × BLK (parte do idle)",
       subtitle = sprintf("num_particles=%s — média ± desvio de %d reps; integral recalculada em R",
                          70000, max(per_blk$reps)),
       x = "BLK (tamanho do bloco do tiling)", y = NULL) +
  theme_minimal(base_size = 12)
ggsave(file.path(plots_dir, "energy_clean_by_blk.png"), p1, width = 9, height = 4.5, dpi = 150)

curve <- samp %>%
  group_by(blk, rep) %>% mutate(t_rel = epoch_s - min(epoch_s)) %>% ungroup() %>%
  filter(rep == 1) %>% mutate(blk = factor(blk, levels = sort(unique(blk))))

p2 <- ggplot(curve, aes(t_rel, power_w, color = blk, group = blk)) +
  geom_line(linewidth = 0.8) + geom_point(size = 1.4) +
  scale_color_viridis_d(name = "BLK", option = pal, end = 0.9) +
  labs(title = "Potência × tempo — execução limpa (parte do idle)",
       subtitle = "rep 1 por BLK; note a rampa de boost a partir do repouso (~10 W)",
       x = "Tempo (s)", y = "Potência (W)") +
  theme_minimal(base_size = 12)
ggsave(file.path(plots_dir, "power_vs_time_clean_by_blk.png"), p2, width = 8, height = 5, dpi = 150)

message("Plots salvos em ", plots_dir)
