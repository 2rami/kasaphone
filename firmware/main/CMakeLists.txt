idf_component_register(SRCS "main.c" "link.c" "panel.c"
                       INCLUDE_DIRS "."
                       REQUIRES bt nvs_flash esp_driver_uart esp_driver_rmt esp_driver_gpio esp_timer)
