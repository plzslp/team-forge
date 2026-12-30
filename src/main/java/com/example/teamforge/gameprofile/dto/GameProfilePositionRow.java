package com.example.teamforge.gameprofile.dto;

import com.example.teamforge.gameprofile.entity.Position;

import java.util.UUID;

public record GameProfilePositionRow(UUID profileId, Position position) {}
