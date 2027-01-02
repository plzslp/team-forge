package com.example.teamforge.gameprofile.service;

import com.example.teamforge.gameprofile.entity.Game;
import org.springframework.core.io.ClassPathResource;
import org.springframework.stereotype.Component;
import tools.jackson.core.type.TypeReference;
import tools.jackson.databind.json.JsonMapper;

import java.io.IOException;
import java.io.InputStream;
import java.util.List;
import java.util.Map;

@Component
public class CharacterCatalog {
    private final Map<Game, List<CharacterInfo>> characters;

    public CharacterCatalog(JsonMapper mapper) throws IOException {
        try (InputStream input = new ClassPathResource("characters.json").getInputStream()) {
            characters = mapper.readValue(input, new TypeReference<>() {});
        }
    }

    public List<CharacterInfo> forGame(Game game) {
        return characters.get(game);
    }

    public boolean contains(Game game, String id) {
        return forGame(game).stream().anyMatch(character -> character.id().equals(id));
    }

    public record CharacterInfo(String id, String name, String imageUrl) {}
}
