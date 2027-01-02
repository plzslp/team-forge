package com.example.teamforge.gameprofile.controller;

import com.example.teamforge.gameprofile.dto.request.GameProfileListRequest;
import com.example.teamforge.gameprofile.dto.response.GameProfilePageResponse;
import com.example.teamforge.gameprofile.entity.Game;
import com.example.teamforge.gameprofile.service.CharacterCatalog;
import com.example.teamforge.gameprofile.service.CharacterCatalog.CharacterInfo;
import com.example.teamforge.gameprofile.service.GameProfileService;
import jakarta.validation.Valid;
import lombok.RequiredArgsConstructor;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.ModelAttribute;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.util.List;

@RestController
@RequestMapping("/api/game-profiles")
@RequiredArgsConstructor
public class GameProfileListController extends GameProfileListApi {
    private final GameProfileService gameProfileService;
    private final CharacterCatalog characterCatalog;

    @Override
    @GetMapping(value = "/characters", produces = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<List<CharacterInfo>> characters(@RequestParam("game") Game game) {
        return ResponseEntity.ok(characterCatalog.forGame(game));
    }

    @Override
    @GetMapping(produces = MediaType.APPLICATION_JSON_VALUE)
    public ResponseEntity<GameProfilePageResponse> findAll(@Valid @ModelAttribute GameProfileListRequest request) {
        return ResponseEntity.ok(gameProfileService.findAll(request));
    }
}
