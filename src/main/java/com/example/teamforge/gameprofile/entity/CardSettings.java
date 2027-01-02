package com.example.teamforge.gameprofile.entity;

import com.fasterxml.jackson.annotation.JsonIgnoreProperties;
import com.fasterxml.jackson.annotation.JsonProperty;
import io.swagger.v3.oas.annotations.media.Schema;
import jakarta.persistence.Column;
import jakarta.persistence.Embeddable;
import jakarta.validation.constraints.Size;

@Embeddable
@JsonIgnoreProperties("opacity")
public record CardSettings(
        @JsonProperty(required = true) @Size(max = 64) @Column(name = "card_character_id", length = 64)
        @Schema(description = "게임별 캐릭터 ID. null이면 그림 제거", nullable = true) String characterId
) {}
